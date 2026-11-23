"""Bounded agent loop: after the tool calls the model asked for have run, the model may be shown their real results
and continue (a next step, a recovery after a failure, or the final answer).

Bounds and savings:
- at most settings.AGENT_MAX_ITERATIONS model turns per request (counted in plan["agent"]["iter"]);
- a model turn is only spent when its result can change what happens: a step FAILED, or the step only READ something
  (list/search/info/read...) whose result the model needs. A plain "open Chrome" that succeeded costs nothing more;
- cancelling (Stop, denied, cancelled task) ends the loop: only completed / failed tasks continue;
- every continuation goes through orchestrator.run_calls -> the same permission/approval pipeline as the first plan;
- the model only ever sees tool results, and its text is checked: after a failed step, the failure is stated first.
"""

import logging
import re
from typing import List

from app.agents import openai_planner
from app.core.config import settings
from app.services import conversation_service, openai_client
from app.tools import openai_schema

log = logging.getLogger("neurodesk.agent")

_OBSERVE = re.compile(
    r"\.(list|list_\w+|search|find|info|read|details|scan|ui_tree|discover|get_\w+|check_\w+|version|recent_projects|web_search|search_results|verify)$"
)
TRACE_LIMIT = 6


def needs_model(tool: str, status: str) -> bool:
    return status == "failed" or (status == "completed" and bool(_OBSERVE.search(tool or "")))


def _trace_text(trace: List[dict]) -> str:
    return "\n".join(
        f"{i + 1}. {t['tool']} -> {'OK' if t['success'] else 'FAILED'}: {t['message']}" for i, t in enumerate(trace)
    )


async def continue_after(
    db, user, command, plan: dict, status: str, output: str, conv, result: dict, run_calls
) -> bool:
    """True when it started a next step or posted a final message. `result` is orchestrator.tool_result()."""
    agent = plan.get("agent")
    if not isinstance(agent, dict) or conv is None or not openai_client.enabled():
        return False
    if status not in ("completed", "failed") or plan.get("next_index") is not None:
        return False  # cancelled/denied: stop; more steps of the plan are still queued: they run first
    tool = result.get("tool") or ""
    if not needs_model(tool, status):
        return False
    it = int(agent.get("iter") or 0)
    if it >= settings.AGENT_MAX_ITERATIONS:
        return False
    entry = {"tool": tool, "success": bool(result.get("success")), "message": (result.get("message") or "")[:300]}
    if status == "completed" and _OBSERVE.search(tool):
        entry["message"] = (
            " ".join((output or "").split())[:1200] or entry["message"]
        )  # a read-only step: the model needs its content
    trace = ([*agent.get("trace", [])] + [entry])[-TRACE_LIMIT:]
    messages = [
        {
            "role": "system",
            "content": openai_planner.SYSTEM
            + "\nYou are continuing a request. Steps already run are listed with their real results. "
            "Continue with more calls only if the request is not finished; otherwise reply in plain text. "
            "If a step FAILED, do not say it worked; try one different approach or explain what failed.",
        },
        {
            "role": "user",
            "content": f"Request: {agent.get('request', command.command)}\n\nSteps so far:\n{_trace_text(trace)}",
        },
    ]
    openai_client.current_conversation.set(conv.id)
    openai_client.current_user.set(user.id)
    try:
        res = await openai_client.chat_async(
            messages, tools=openai_schema.all_tools(), max_tokens=1200, purpose="agent"
        )
    except openai_client.OpenAIError as exc:
        log.info("agent continuation stopped: %s", exc.code)
        return False
    planned = openai_planner.interpret(res)
    nxt = {"iter": it + 1, "request": agent.get("request", ""), "trace": trace}
    if planned and planned["type"] == "calls":
        await run_calls(
            db,
            user,
            command.device_id,
            agent.get("request", command.command),
            planned["calls"],
            conv,
            "",
            0,
            chained_from=command.id,
            agent=nxt,
        )
        return True
    text = None
    if planned and planned["type"] in ("answer",):
        text = planned["text"]
    elif planned and planned["type"] == "clarify":
        text = planned["question"]
    elif planned and planned["type"] in ("unsupported", "unsafe"):
        text = planned["reason"]
    if not text:
        return False
    if status == "failed" and not trace[-1]["success"]:
        text = f"That step failed: {trace[-1]['message']}\n{text}"  # never let a cheerful sentence hide a failed step
    msg = conversation_service.add_message(db, conv, "assistant", text[:1500], "text", command.id, {"agent": True})
    await conversation_service.push_message(db, user.id, msg)
    return True
