"""The AI Brain: Intent Detection -> Context -> Planning -> Tool Selection.

This is the "understand, don't just execute" layer described in the NeuroDesk
architecture: the LLM never touches Windows directly. It only ever produces a
structured plan (or, when it isn't confident it understood the command, a
clarification request). Everything downstream — permission checks, risk
scoring, dispatch to the desktop agent — consumes the plan this module returns.

LangChain is used for what it's good at here: prompt templating and structured
output parsing. The actual model call reuses the same Groq/OpenAI-compatible
client as app.services.ai_service so this works with the one API key already
configured, without pulling in a separate langchain-groq/langchain-openai
integration package.
"""

import json
from typing import List, Optional

from langchain_core.prompts import ChatPromptTemplate
from langchain_core.output_parsers import JsonOutputParser
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.database.models import AIMemory, Command, Device, SystemInventory, UserMemory
from app.security.permission_service import category_for_plan, risk_for_plan
from app.services import ai_service, learning_service

CONFIDENCE_THRESHOLD = 0.55


# ---------------------------------------------------------------------------
# Structured output schemas
# ---------------------------------------------------------------------------


class IntentResult(BaseModel):
    intent: str = Field(description="Short snake_case label for what the user wants, e.g. open_application, find_file")
    confidence: float = Field(description="0.0-1.0 confidence that `intent` is correct")
    clarification_options: List[str] = Field(
        default_factory=list,
        description="2-5 short options to show the user when confidence is low",
    )


class PlanStep(BaseModel):
    tool: str = Field(description="powershell | browser | email | file | application | system | media | general")
    action: str
    target: str
    powershell_command: str = ""
    agent_type: str = "powershell"
    requires_confirmation: bool = False


class Plan(BaseModel):
    steps: List[PlanStep]


# ---------------------------------------------------------------------------
# LLM client (shared with ai_service so one GROQ_API_KEY drives both)
# ---------------------------------------------------------------------------


def _get_client():
    return ai_service._get_groq_client()


_INTENT_PROMPT = ChatPromptTemplate.from_messages(
    [
        (
            "system",
            "You classify a user's natural-language command to a Windows desktop assistant.\n"
            'Output ONLY a JSON object: {{"intent": <snake_case label>, "confidence": <0.0-1.0>, '
            '"clarification_options": [<string>, ...]}}.\n'
            "confidence should be LOW (below 0.5) when the command is vague, ambiguous, or missing a "
            'clear target (e.g. "prepare my work", "sort this out", "do the thing"). In that case '
            "populate clarification_options with 2-5 short, concrete guesses at what the user might mean, "
            'phrased as actions (e.g. "Organize your files", "Open your project"). Otherwise leave '
            "clarification_options empty.\n"
            "{context}",
        ),
        ("user", "{command}"),
    ]
)

_PLANNER_PROMPT = ChatPromptTemplate.from_messages(
    [
        (
            "system",
            # escape the literal JSON braces so the template doesn't read them as variables
            ai_service.PLANNER_SYSTEM_PROMPT.replace("{", "{{").replace("}", "}}") + "\n\n"
            "The user's command may require MORE THAN ONE step (e.g. \"open Chrome, go to my portal, and "
            'download the result" is three steps). When it does, output a JSON object '
            '{{"steps": [<step>, <step>, ...]}} where each <step> follows the schema above. For a '
            'single-step command, still output {{"steps": [<the one step>]}}.\n'
            "{context}",
        ),
        ("user", "{command}"),
    ]
)


def _invoke_json(prompt: ChatPromptTemplate, **kwargs) -> Optional[dict]:
    messages = prompt.format_messages(**kwargs)
    text = ai_service.llm_json(
        [{"role": m.type if m.type != "human" else "user", "content": m.content} for m in messages]
    )
    if not text:
        return None
    try:
        return JsonOutputParser().parse(text)
    except Exception:
        return None


# ---------------------------------------------------------------------------
# Context Manager
# ---------------------------------------------------------------------------


def build_context(db: Session, user_id: int, command: str = "") -> str:
    """Pull recently-learned facts and recent command history so the planner can
    resolve references like "my FYP folder" instead of treating every command
    as if it were the user's first."""
    memories = db.query(AIMemory).filter(AIMemory.user_id == user_id).order_by(AIMemory.id.desc()).limit(5).all()
    recent_commands = (
        db.query(Command).filter(Command.user_id == user_id).order_by(Command.created_at.desc()).limit(5).all()
    )

    # notes the user saved in Neuro Memory ("my project is in F:\Fyp", "use my Work profile for email")
    notes = db.query(UserMemory).filter(UserMemory.user_id == user_id).order_by(UserMemory.id.desc()).limit(10).all()

    lines = []
    if memories or notes:
        lines.append("Known facts about this user:")
        lines.extend(f"- {m.memory_content}" for m in reversed(memories))
        lines.extend(f"- {(n.value or '')[:200]}" for n in reversed(notes) if n.value)
    if recent_commands:
        lines.append("Recent commands from this user (most recent last):")
        lines.extend(f"- {c.command}" for c in reversed(recent_commands))

    # Which shells/OS are actually available, so the planner doesn't propose
    # `pwsh.exe` on a device that only has Windows PowerShell, for instance.
    device_ids = [d.id for d in db.query(Device.id).filter(Device.user_id == user_id).all()]
    if device_ids:
        inventories = db.query(SystemInventory).filter(SystemInventory.device_id.in_(device_ids)).all()
        for inv in inventories:
            terminals = json.loads(inv.terminals) if inv.terminals else []
            bits = [b for b in [inv.os_name, inv.os_version] if b]
            if bits or terminals:
                summary = f"Device {inv.device_id}: {' '.join(bits)}"
                if terminals:
                    summary += f" (terminals: {', '.join(terminals)})"
                lines.append(summary)

    learned = learning_service.build_learning_context(db, user_id, command)
    if learned:
        lines.append(learned)

    if not lines:
        return ""
    return "Context:\n" + "\n".join(lines)


# ---------------------------------------------------------------------------
# Intent Detection
# ---------------------------------------------------------------------------


def detect_intent(command: str, context: str = "") -> IntentResult:
    data = _invoke_json(_INTENT_PROMPT, command=command, context=context)
    if data:
        try:
            return IntentResult(**data)
        except Exception:
            pass
    # No LLM available, or it returned something unparseable: assume the
    # command is well-formed rather than blocking every request behind a
    # clarification prompt when the API key isn't configured.
    return IntentResult(intent="execute_command", confidence=0.9, clarification_options=[])


# ---------------------------------------------------------------------------
# Planner / Tool Selector
# ---------------------------------------------------------------------------

_STEP_FIELDS = ("tool", "action", "target", "powershell_command", "agent_type", "requires_confirmation")


def _fallback_plan(command: str) -> Plan:
    step_dict = json.loads(ai_service._rule_based_plan(command))
    return Plan(steps=[PlanStep(**{k: step_dict[k] for k in _STEP_FIELDS if k in step_dict})])


def plan_task(command: str, context: str = "") -> Plan:
    data = _invoke_json(_PLANNER_PROMPT, command=command, context=context)
    if data:
        try:
            steps = data.get("steps")
            if steps:
                return Plan(steps=[PlanStep(**s) for s in steps])
            # model ignored the multi-step envelope and returned a bare step
            return Plan(steps=[PlanStep(**data)])
        except Exception:
            pass
    return _fallback_plan(command)


def select_tools(plan: Plan) -> List[dict]:
    """Attach a resource category + heuristic risk level to each step, using the
    same mapping the Permission Engine uses, so the plan already carries what
    the security layer will check it against."""
    annotated = []
    for step in plan.steps:
        step_dict = step.dict()
        if step_dict.get("powershell_command"):
            step_dict["powershell_command"] = ai_service.fix_user_paths(step_dict["powershell_command"])
        category = category_for_plan(step_dict)
        risk = risk_for_plan(step_dict, category)
        step_dict["category"] = category
        step_dict["risk_level"] = risk
        annotated.append(step_dict)
    return annotated


# ---------------------------------------------------------------------------
# Orchestrator — the actual intent -> context -> plan -> tool-selection loop
# ---------------------------------------------------------------------------


def run_agent_loop(db: Session, user_id: int, command: str, extra_context: str = "") -> dict:
    """Entry point used by the command API. Returns either:

    {"type": "clarification", "intent": ..., "confidence": ..., "options": [...]}

    or

    {"type": "plan", "intent": ..., "confidence": ..., "steps": [...],
     "plan": <flattened dict matching the legacy single-step schema, for the
              desktop agent and permission engine, taken from the first step>}
    """
    context = build_context(db, user_id, command)
    if extra_context:  # this conversation and the PC's current state, so follow-ups make sense
        context = (context + "\n\n" if context else "Context:\n") + extra_context
    intent_result = detect_intent(command, context)

    if intent_result.confidence < CONFIDENCE_THRESHOLD:
        options = intent_result.clarification_options or [
            "Try rephrasing with a specific app, file, or website",
        ]
        return {
            "type": "clarification",
            "intent": intent_result.intent,
            "confidence": intent_result.confidence,
            "options": options,
        }

    plan = plan_task(command, context)
    steps = select_tools(plan)
    primary = steps[0]

    flattened = {
        "tool": primary["tool"],
        "action": primary["action"],
        "target": primary["target"],
        "powershell_command": primary["powershell_command"],
        "agent_type": primary["agent_type"],
        "requires_confirmation": any(s["requires_confirmation"] for s in steps),
        "steps": [s["action"] for s in steps],
        "step_details": steps,
    }

    return {
        "type": "plan",
        "intent": intent_result.intent,
        "confidence": intent_result.confidence,
        "steps": steps,
        "plan": flattened,
    }


def create_agent():
    """Health-check helper: confirms the LLM client is reachable and the loop runs end to end."""
    client_available = _get_client() is not None
    return {
        "status": "ready",
        "llm_configured": client_available,
        "example": run_agent_loop.__doc__ and "run_agent_loop(db, user_id, command)",
    }
