"""TaskOrchestrator: carries a request from tool calls to a finished, verified, recorded result.

  tool calls (from the AI planner or the rules in direct_tools)
    -> resolve choices (browser / profile / PC)  ... ask in the chat when needed, and wait
    -> build each call from the Tool Registry      ... validated template, never model-written code
    -> Permission Engine -> send to the PC          ... dispatch_service.create_and_dispatch (per step)
    -> the PC reports back                          ... /commands/{id}/status
    -> on_task_finished: next step, or the screenshot of the result, or stop on failure

A request of several steps runs one step at a time: each step is its own task (its own permission check,
progress and result in the chat), and the next one starts only when the PC has reported the previous one
completed. A failed step stops the rest and says so.
"""

import json
import logging
import re
from datetime import datetime
from typing import List, Optional

from sqlalchemy.orm import Session

from app.database.models import Command, Conversation, Device, TaskExecution, User
from app.services import conversation_service, device_state_service, selection_service, step_service
from app.services.event_service import emit_event
from app.tools import registry
from app.tools.registry import ToolError
from app.websocket.manager import manager
from app.websocket.protocol import build_message

log = logging.getLogger("neurodesk.orchestrator")


# ------------------------------------------------------------------ helpers


def _conv(db: Session, command: Command) -> Optional[Conversation]:
    if not command.conversation_id:
        return None
    return db.query(Conversation).filter(Conversation.id == command.conversation_id).first()


async def _to_user(db: Session, user_id: int, device_id: Optional[int], envelope: dict) -> None:
    if device_id is not None:
        await manager.send_to_device(envelope, device_id)
        return
    for d in db.query(Device).filter(Device.user_id == user_id).all():
        await manager.send_to_device(envelope, d.id)


def _already_chained(db: Session, command_id: int) -> bool:
    """The PC can report the same result twice; a follow-on task must only be started once."""
    return (
        db.query(Command)
        .filter(
            (Command.execution_plan.like(f'%"chained_from": {command_id},%'))
            | (Command.execution_plan.like(f'%"chained_from": {command_id}}}%'))
        )
        .first()
        is not None
    )


async def _closed_task(
    db: Session,
    user: User,
    device_id: Optional[int],
    text: str,
    conv,
    status: str,
    output: str,
    plan: Optional[dict] = None,
) -> Command:
    """A task that ends without going to the PC (an answer, something that cannot be done)."""
    from app.services.dispatch_service import finish_in_conversation

    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=text[:2000],
        status=status,
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps(plan or {}),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    db.add(TaskExecution(command_id=command.id, status=status, result=output, ended_at=datetime.utcnow()))
    db.commit()
    if conv:
        msg = conversation_service.add_task_message(db, conv, command)
        await conversation_service.push_message(db, user.id, msg, command.status)
    await emit_event(db, command, status, output[:200])
    await finish_in_conversation(db, command, status, output)
    await _to_user(
        db,
        user.id,
        device_id,
        build_message(
            "task.result", {"command_id": command.id, "status": status, "output": output}, task_id=str(command.id)
        ),
    )
    return command


async def answer(db: Session, user: User, device_id: Optional[int], text: str, reply: str, conv) -> Command:
    return await _closed_task(
        db, user, device_id, text, conv, "completed", reply, {"tool": "general", "action": "answer"}
    )


async def cannot(
    db: Session, user: User, device_id: Optional[int], text: str, reason: str, conv, code: str = "INVALID_REQUEST"
) -> Command:
    return await _closed_task(
        db, user, device_id, text, conv, "failed", reason, {"tool": "general", "action": "refused", "error_code": code}
    )


# ------------------------------------------------------------------ asking for a choice


async def ask_selection(
    db: Session, user: User, device_id: Optional[int], text: str, selection: dict, conv, pending: dict
) -> Command:
    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=text[:2000],
        status=selection_service.PENDING_STATUS,
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps({"type": "selection", "selection": selection, "pending": pending}),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    labels = [o["label"] for o in selection["options"]]
    if conv:
        msg = conversation_service.add_message(
            db,
            conv,
            "assistant",
            selection["question"],
            "text",
            command.id,
            {"selection": selection["kind"], "options": labels},
        )
        await conversation_service.push_message(db, user.id, msg, command.status)
    await emit_event(db, command, "waiting_selection", selection["question"])
    # `clarification` is what the phone already shows as buttons; `task.waiting_selection` is the full event
    await _to_user(
        db,
        user.id,
        device_id,
        build_message(
            "task.waiting_selection",
            {
                "command_id": command.id,
                "conversation_id": command.conversation_id,
                "kind": selection["kind"],
                "question": selection["question"],
                "options": selection["options"],
            },
            task_id=str(command.id),
        ),
    )
    await _to_user(
        db,
        user.id,
        device_id,
        build_message(
            "clarification",
            {
                "command_id": command.id,
                "intent": "selection." + selection["kind"],
                "question": selection["question"],
                "options": labels,
            },
            task_id=str(command.id),
        ),
    )
    return command


async def resume_if_answer(db: Session, user: User, conv, text: str) -> Optional[Command]:
    """If the last thing asked in this chat was a choice and this message answers it, carry on with the task
    that was waiting. A message that is not an answer closes the question and is handled as a new request."""
    pending = selection_service.pending_for(db, conv.id)
    if pending is None:
        return None
    plan = json.loads(pending.execution_plan or "{}")
    sel, waiting = plan.get("selection") or {}, plan.get("pending") or {}
    choice = selection_service.match_option(text, sel.get("options") or [])
    if choice is None:
        pending.status = "cancelled"
        db.commit()
        await emit_event(db, pending, "cancelled", "Not answered: a new request came instead")
        return None
    pending.status = "completed"
    db.commit()
    await emit_event(db, pending, "selection_made", f"You chose {choice['label']}")
    remember = selection_service.wants_remembered(text)
    kind, value = sel.get("kind"), str(choice["value"])

    if kind == "device":
        if remember:
            selection_service.set_pref(db, user.id, "preferred_device", value)
        from app.api.commands import plan_and_dispatch  # here: commands imports this module

        return await plan_and_dispatch(
            db, user, int(value), waiting.get("text", ""), waiting.get("source", ""), conv.id, record=False
        )

    calls: List[dict] = waiting.get("calls") or []
    index = int(waiting.get("index") or 0)
    if not calls or index >= len(calls):
        return None
    args = dict(calls[index].get("arguments") or {})
    if kind == "browser":
        args["browser"] = value
        if remember:
            selection_service.set_pref(db, user.id, "preferred_browser", value)
    elif kind == "profile":
        args["profile"] = value
        if remember and sel.get("browser"):
            selection_service.set_pref(db, user.id, selection_service.PROFILE_PREF + sel["browser"], value)
    calls[index] = {**calls[index], "arguments": args}
    return await run_calls(
        db, user, pending.device_id, waiting.get("text", ""), calls, conv, waiting.get("source", ""), index
    )


# ------------------------------------------------------------------ running tool calls


async def run_calls(
    db: Session,
    user: User,
    device_id: int,
    text: str,
    calls: List[dict],
    conv,
    source: str = "",
    index: int = 0,
    chained_from: Optional[int] = None,
    agent: Optional[dict] = None,
) -> Command:
    """Starts calls[index]: resolves what must be chosen, builds it from the registry and dispatches it.
    The calls after it wait on the plan and are started by on_task_finished."""
    from app.services.dispatch_service import create_and_dispatch

    state = device_state_service.get_state(db, device_id)
    call = calls[index]
    tool = registry.get(call.get("tool"))
    if tool is None:
        return await cannot(
            db, user, device_id, text, f"I don't have a tool called {call.get('tool')}.", conv, "UNKNOWN_TOOL"
        )
    args = dict(call.get("arguments") or {})
    pending = {"calls": calls, "index": index, "text": text, "source": source}

    if call.get("tool") in ("software.install", "software.update", "software.uninstall") and conv is not None:
        # never a raw `winget --id <name>`: find the exact package, show it, confirm, install, verify (terminal_chat)
        from app.services import terminal_chat

        verb = call["tool"].split(".")[1]
        if index + 1 < len(calls):
            msg = conversation_service.add_message(
                db,
                conv,
                "assistant",
                "I will do the software step first (it needs your confirmation). The steps after it did not start: "
                "ask for them again once it is installed.",
                "text",
                None,
                {"status": "stopped"},
            )
            await conversation_service.push_message(db, user.id, msg)
        started = await terminal_chat.start_software(
            db, user, device_id, conv, verb, terminal_chat.split_names(str(args.get("name") or "")), source or "mobile"
        )
        if started is not None:
            return started

    if call.get("tool") in ("email.send", "email.compose") and conv is not None:
        # an email is never sent straight from a request: the draft is shown first and only an approval sends it (mail_draft.py)
        from app.services import mail_draft

        if index + 1 < len(calls):
            msg = conversation_service.add_message(
                db,
                conv,
                "assistant",
                "I will draft the email first (you approve it before it is sent). "
                "The steps after it did not start: ask for them again once the email is done.",
                "text",
                None,
                {"status": "stopped"},
            )
            await conversation_service.push_message(db, user.id, msg)
        drafted = await mail_draft.begin(db, user, device_id, conv, mail_draft.fields_from(args), source or "mobile")
        if drafted is not None:
            return drafted

    if tool.needs_browser:
        args, selection = selection_service.resolve_browser(
            db, user.id, device_id, state, args, in_chat=conv is None or selection_service.chat_used_browser(db, conv)
        )
        calls = [*calls[:index], {**call, "arguments": args}, *calls[index + 1 :]]
        pending["calls"] = calls
        if selection and selection["kind"] == "discover_profiles":
            return await _discover_profiles(
                db, user, device_id, selection["browser"], pending, conv, source, chained_from
            )
        if selection and conv is None:
            # a schedule / workflow has nobody to ask: it needs the defaults set beforehand
            return await cannot(
                db,
                user,
                device_id,
                text,
                f"{selection['question']} Set a default in Settings so this can run unattended.",
                conv,
                "SELECTION_REQUIRED",
            )
        if selection:
            return await ask_selection(db, user, device_id, text, selection, conv, pending)

    try:
        label, plan = registry.build(
            call["tool"],
            args,
            {"state": state, "user_email": user.email, "browser_install_id": getattr(conv, "browser_install_id", None)},
        )
    except ToolError as exc:
        if index > 0:
            exc.message = f"Step {index + 1} of {len(calls)} could not start: {exc.message}"
        return await cannot(db, user, device_id, text, exc.message, conv, exc.code)

    total = len(calls)
    plan["sequence"] = {"index": index, "total": total}
    if index + 1 < total:
        plan["calls"] = calls
        plan["next_index"] = index + 1
    plan["origin_text"] = text[:500]
    if (
        agent is not None
    ):  # planned by the model's native tool calling: the agent loop may continue after it (app/agents/agent_loop.py)
        plan["agent"] = agent
    if chained_from is not None:
        plan["chained_from"] = chained_from
    if total > 1:
        label = f"Step {index + 1} of {total}: {label}"
    command = await create_and_dispatch(
        db, user, device_id, label, plan, source=source, conversation_id=conv.id if conv else None
    )
    step_service.record(db, command, chained_from)
    return command


async def _discover_profiles(db, user, device_id, browser, pending, conv, source, chained_from):
    from app.services.dispatch_service import create_and_dispatch

    label, plan = registry.build("browser.list_profiles", {"browser": browser})
    plan["resume"] = pending
    if chained_from is not None:
        plan["chained_from"] = chained_from
    command = await create_and_dispatch(
        db,
        user,
        device_id,
        f"Check which {selection_service.BROWSER_LABEL[browser]} profiles this PC has",
        plan,
        source=source,
        conversation_id=conv.id if conv else None,
    )
    step_service.record(db, command, chained_from)
    return command


# ------------------------------------------------------------------ after the PC reports

_ERROR_CODES = [
    (
        "SESSION_LOCKED",
        re.compile(
            r"\b(locked|lock screen|no interactive|interactive (windows )?session|desktop is not available)\b", re.I
        ),
    ),
    ("STOPPED", re.compile(r"emergency stop", re.I)),
    (
        "PERMISSION_DENIED",
        re.compile(
            r"access (to the path .* )?is denied|UnauthorizedAccess|requires elevation|not have permission", re.I
        ),
    ),
    (
        "APP_NOT_FOUND",
        re.compile(
            r"could not find an app|is not installed|was not found on this pc|not recognized as the name of a cmdlet",
            re.I,
        ),
    ),
    (
        "PATH_NOT_FOUND",
        re.compile(
            r"nothing exists at|does not exist|there is no (file|folder)|could not find a folder or file|cannot find path",
            re.I,
        ),
    ),
    ("ALREADY_EXISTS", re.compile(r"already exists", re.I)),
    ("TIMEOUT", re.compile(r"timed? ?out|timeout", re.I)),
    ("SIGN_IN_REQUIRED", re.compile(r"sign in first|asks you to sign in", re.I)),
    (
        "DEPENDENCY_MISSING",
        re.compile(
            r"ModuleNotFoundError|No module named|Cannot find module|ERR_MODULE_NOT_FOUND|Target of URI doesn't exist|pub get|could not resolve dependencies",
            re.I,
        ),
    ),
]

_RECOVERY = {
    "DEPENDENCY_MISSING": ["Install the project dependencies", "Run it again"],
    "SESSION_LOCKED": [],
    "APP_NOT_FOUND": [],
}


def classify_error(output: str) -> str:
    for code, rx in _ERROR_CODES:
        if rx.search(output or ""):
            return code
    return "EXECUTION_FAILED"


def tool_result(command: Command, status: str, output: str) -> dict:
    """The standard result of a tool call: {success, tool, message, data?, error_code?, screenshot_required}."""
    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        plan = {}
    tool = plan.get("registry_tool") or f"{plan.get('tool', 'general')}.{plan.get('action', 'execute')}"
    message = conversation_service.first_line(output or "", 300)
    out = {
        "success": status == "completed",
        "tool": tool,
        "message": message
        or {"completed": "Done.", "cancelled": "Stopped.", "denied": "Blocked by your permission settings."}.get(
            status, "Failed."
        ),
    }
    if plan.get("arguments"):
        out["data"] = plan["arguments"]
    if status == "failed":
        out["error_code"] = plan.get("error_code") or classify_error(output)
    out["screenshot_required"] = bool(plan.get("screenshot_target")) and status == "completed"
    return out


async def on_task_finished(db: Session, command: Command, status: str, output: str) -> None:
    """Called once a task's result is in the chat: start the next step, the profile choice, or the screenshot;
    or explain that the remaining steps were not run."""
    from app.understanding import learning

    learning.record_task_outcome(db, command, status, output)  # what happened to how the message was understood
    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        return
    user = db.query(User).filter(User.id == command.user_id).first()
    if not user:
        return
    conv = _conv(db, command)

    if status == "completed":
        if _already_chained(db, command.id):
            return
        if plan.get("resume"):  # the browser's profiles are known now: remember them and continue
            r = plan["resume"]
            browser = plan.get("target")
            profiles = selection_service.parse_profiles(output)
            state = device_state_service.get_state(db, command.device_id)
            cached = dict(state.get("browser_profiles") or {})
            cached[browser] = profiles
            device_state_service.merge_state(db, command.device_id, {"browser_profiles": cached})
            await run_calls(
                db,
                user,
                command.device_id,
                r.get("text", ""),
                r.get("calls") or [],
                conv,
                r.get("source", ""),
                int(r.get("index") or 0),
                chained_from=command.id,
            )
            return
        nxt = plan.get("next_index")
        calls = plan.get("calls") or []
        if nxt is not None and nxt < len(calls):
            await run_calls(
                db,
                user,
                command.device_id,
                plan.get("origin_text", command.command),
                calls,
                conv,
                "",
                int(nxt),
                chained_from=command.id,
                agent=plan.get("agent"),
            )
            return
        target = plan.get("screenshot_target")
        if (
            target is not None
            and conv is not None
            and selection_service.get_pref(db, user.id, "auto_screenshot") != "off"
        ):
            await _auto_screenshot(db, user, command, target, conv)
        await _agent_next(db, user, command, plan, status, output, conv)
        return

    if status == "failed":
        seq = plan.get("sequence") or {}
        if conv is not None and plan.get("next_index") is not None:
            left = int(seq.get("total", 0)) - int(seq.get("index", 0)) - 1
            msg = conversation_service.add_message(
                db,
                conv,
                "assistant",
                f"Step {int(seq.get('index', 0)) + 1} of {seq.get('total')} failed, so I stopped there. "
                f"The remaining {left} step{'s' if left != 1 else ''} did not run.",
                "text",
                command.id,
                {"status": "stopped"},
            )
            await conversation_service.push_message(db, user.id, msg)
        code = classify_error(output)
        options = _RECOVERY.get(code) or []
        if code == "SESSION_LOCKED" and conv is not None:
            msg = conversation_service.add_message(
                db,
                conv,
                "assistant",
                "The computer is locked. This task needs an unlocked Windows session; unlock the PC and send it again.",
                "text",
                command.id,
                {"error_code": code},
            )
            await conversation_service.push_message(db, user.id, msg)
        if options and conv is not None and plan.get("project_kind") != "install":
            await _to_user(
                db,
                user.id,
                command.device_id,
                build_message(
                    "clarification",
                    {
                        "command_id": command.id,
                        "intent": "recovery." + code.lower(),
                        "question": "Want me to try to fix it?",
                        "options": options,
                    },
                    task_id=str(command.id),
                ),
            )
        await _agent_next(db, user, command, plan, status, output, conv)


async def _agent_next(db, user, command, plan, status, output, conv) -> None:
    """The bounded agent loop (only for requests planned by OpenAI tool calling); it never breaks the task that just finished."""
    if not plan.get("agent"):
        return
    try:
        from app.agents import agent_loop

        await agent_loop.continue_after(
            db, user, command, plan, status, output, conv, tool_result(command, status, output), run_calls
        )
    except Exception as exc:
        log.warning("agent loop stopped: %s", str(exc)[:200])


async def _auto_screenshot(db: Session, user: User, command: Command, target: dict, conv) -> None:
    """The screenshot after a completed task, of the app the task was about. It is part of the task the user
    already allowed; it is announced in the chat like any task, and can be turned off (auto_screenshot=off)."""
    from app.services.dispatch_service import create_and_dispatch

    app = str(target.get("app") or "")
    if app and not re.fullmatch(r"[A-Za-z0-9 ._()+&'\-]{1,80}", app):
        app = ""
    label, plan = registry.screenshot_plan(app, soft=True, delay=int(target.get("delay") or 0))
    plan.update(
        {
            "registry_tool": "screenshot.application" if app else "screenshot.desktop",
            "registry_risk": "sensitive",
            "chained_from": command.id,
            "chained_from_allowed": True,
            "auto_screenshot": True,
        }
    )
    shot = await create_and_dispatch(
        db,
        user,
        command.device_id,
        "Screenshot of the result" + (f" ({app})" if app else ""),
        plan,
        source="mobile",
        conversation_id=conv.id,
    )
    step_service.record(db, shot, command.id)
