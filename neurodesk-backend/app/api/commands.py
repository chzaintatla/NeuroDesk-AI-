import json
import re
from datetime import datetime
from typing import Optional
from fastapi import APIRouter, Depends, HTTPException
from fastapi.concurrency import run_in_threadpool
from pydantic import BaseModel
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user, get_user_or_device_owner
from app.database.models import User, Command, Device, TaskExecution, CommandHistory, SystemInventory
from app.schemas.command_schema import CommandCreate, CommandOut
from app.agents import tool_planner
from app.services.dispatch_service import create_and_dispatch, send_task, finish_in_conversation, stop_device
from app.security import permission_service
from app.services import (
    browser_chat,
    context_service,
    conversation_service,
    dev_chat,
    email_chat,
    file_chat,
    device_state_service,
    direct_tools,
    orchestrator,
    selection_service,
    step_service,
)
from app.api import quick_actions
from app.services.event_service import emit_event, events_for
from app.services.notify_service import notify
from app.services.learning_service import record_outcome
from app.websocket.manager import manager
from app.websocket.protocol import build_message
from app.understanding import pipeline as understanding

router = APIRouter(prefix="/commands", tags=["Commands"])


async def _try_answer_from_inventory(db: Session, user_id: int, device_id: int, command: Command) -> bool:
    """Answers a system.info request straight from the stored SystemInventory
    row instead of dispatching to the device. Returns False (and does
    nothing) if there's no inventory yet, so the caller falls back to the
    normal permission+dispatch path — the agent hasn't discovered anything
    for a brand-new device until it's actually run once."""
    inventory = db.query(SystemInventory).filter(SystemInventory.device_id == device_id).first()
    if not inventory:
        return False

    terminals = json.loads(inventory.terminals) if inventory.terminals else []
    lines = []
    if inventory.os_name:
        lines.append(f"OS: {inventory.os_name} {inventory.os_version or ''}".strip())
    if inventory.architecture:
        lines.append(f"Architecture: {inventory.architecture}")
    if inventory.hostname:
        lines.append(f"Hostname: {inventory.hostname}")
    if inventory.cpu_count:
        lines.append(f"CPU cores: {inventory.cpu_count}")
    if inventory.memory_total_gb:
        lines.append(f"RAM: {inventory.memory_total_gb} GB")
    if inventory.disk_total_gb:
        lines.append(f"Disk: {inventory.disk_total_gb} GB")
    if terminals:
        lines.append(f"Available terminals: {', '.join(terminals)}")
    answer = "\n".join(lines) if lines else "No system information recorded for this device yet."

    command.status = "completed"
    db.commit()
    await emit_event(db, command, "completed", "Answered from the PC's stored details")
    await finish_in_conversation(db, command, "completed", answer)

    await manager.send_to_device(
        build_message(
            "task.result", {"command_id": command.id, "status": "completed", "output": answer}, task_id=str(command.id)
        ),
        device_id,
    )
    return True


def _connected_pcs() -> list:
    return [d for d in manager.online_device_ids() if manager.has_desktop(d)]


async def plan_and_dispatch(
    db: Session,
    user: User,
    device_id: Optional[int],
    text: str,
    source: str = "",
    conversation_id: int = None,
    record: bool = True,
    client_message_id: Optional[str] = None,
    tz_offset_minutes: Optional[int] = None,
) -> Command:
    """One typed request, end to end. The understanding layer (app/understanding) reads it first; this wrapper only ties
    its reading of the message to the task that came of it, for evaluation and outcome learning."""
    token = understanding.begin()
    command = None
    try:
        command = await _route_request(
            db, user, device_id, text, source, conversation_id, record, client_message_id, tz_offset_minutes
        )
        return command
    finally:
        understanding.finish(db, command, token)


async def _route_request(
    db: Session,
    user: User,
    device_id: Optional[int],
    text: str,
    source: str = "",
    conversation_id: int = None,
    record: bool = True,
    client_message_id: Optional[str] = None,
    tz_offset_minutes: Optional[int] = None,
) -> Command:
    """One typed request, end to end: (save it in its chat) -> an answer to a question NeuroDesk asked? carry
    on with that task -> which PC -> understand it in the light of the chat and the PC's current state ->
    tool calls -> choices / permission -> send to the PC. Used by POST /commands/send and by
    POST /conversations/{id}/messages. `record=False` when the message is already saved (a resumed request)."""
    if device_id is not None:
        device = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
        if not device:
            raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    conv = None
    extra_context = ""
    email_chat.remember_tz(db, user.id, tz_offset_minutes)  # "today" / "yesterday" mean the user's own day
    if conversation_id:
        conv = conversation_service.get_owned(db, user.id, conversation_id)
        if not conv:
            raise HTTPException(status_code=404, detail="Conversation not found")
        if client_message_id and record:
            # the app resent a message it already sent (a retry after a dropped connection): do not run it twice
            earlier = conversation_service.find_by_client_id(db, conv.id, client_message_id)
            if earlier is not None:
                done = conversation_service.command_after(db, conv.id, earlier)
                if done is None:
                    raise HTTPException(status_code=409, detail="This message is already being handled")
                return done
        # what the planner is told must be built BEFORE this message is added, so it sees only what came earlier
        extra_context = context_service.build_chat_context(db, conv.id, device_id) if device_id is not None else ""
        if record:
            user_msg = conversation_service.add_message(
                db, conv, "user", text[:2000], meta={"source": source or "mobile"}, client_message_id=client_message_id
            )
            if conversation_service.set_provisional_title(conv, text):
                db.commit()
            await conversation_service.push_message(db, user.id, user_msg)
            if db.query(conversation_service.Message).filter_by(conversation_id=conv.id, role="user").count() == 2:
                # a couple of messages in: let the model write a better title, without making the user wait
                import asyncio

                asyncio.create_task(conversation_service.improve_title_later(conv.id, user.id))

    # An answer to "Which browser / profile / PC?" continues the task that asked it.
    if conv is not None and record and not STOP_WORDS.match(text):
        resumed = await orchestrator.resume_if_answer(db, user, conv, text)
        if resumed is not None:
            return resumed

    if device_id is None:  # no PC named: the default one, the only one connected, or ask
        device_id, selection = selection_service.pick_device(db, user.id, _connected_pcs())
        if selection is not None:
            return await orchestrator.ask_selection(
                db, user, None, text, selection, conv, {"text": text, "source": source}
            )
        if device_id is None:
            raise HTTPException(
                status_code=404, detail="No PC is paired with your account yet. Pair one from the desktop app first."
            )
        if conv is not None:
            extra_context = context_service.build_chat_context(db, conv.id, device_id)

    # Before "cancel" is read as a stop: an email draft waiting for approval: "approve" sends it, "cancel" drops it, "make it shorter" rewrites it (app/services/mail_draft.py)
    from app.services import mail_draft

    drafted = await mail_draft.handle(db, user, device_id, text, conv, source or "mobile")
    if drafted is not None:
        return drafted

    # "stop" / "cancel" / "emergency stop": stop what is running now, before anything else
    if STOP_WORDS.match(text):
        understanding.cancel_pending(db, user, conv)
        from app.services import ui_loop

        ui_loop.cancel(conv.id if conv is not None else None)  # a running "use <app> to ..." stops before its next step
        return await _stop_from_chat(db, user, device_id, text, conv)

    # Command understanding (app/understanding): typos and voice slips, "it" / "that file", impossible, unsafe or
    # under-specified requests are settled here; anything else continues below, with the references filled in.
    understood = await understanding.handle(db, user, device_id, text, conv, source or "mobile")
    if understood.command is not None:
        return understood.command
    text = understood.text
    if understood.hint:
        extra_context = (extra_context + "\n\n" if extra_context else "") + understood.hint

    # "open the file manager", "open downloads in C drive": the PC's storage in the chat, before the browser (which may be in use in this
    # chat) or the app handler ("already open") can take it
    from app.services import file_chat as _file_chat

    stored = await _file_chat.handle_manager(db, user, device_id, text, conv, source or "mobile")
    if stored is not None:
        return stored

    # Browser automation in the chosen profile (app/services/browser_chat.py): only when browsing is asked for or a
    # profile is already in use in this chat
    from app.services import form_service

    formed = await form_service.handle(db, user, device_id, text, conv, source or "mobile")
    if formed is True:  # answered in the chat: the newest task of this conversation is the answer / step just made
        formed = db.query(Command).filter(Command.conversation_id == conv.id).order_by(Command.id.desc()).first()
    if formed is not None:
        return formed
    browsed = await browser_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if browsed is not None:
        return browsed

    # "search ...", "show me office chairs": cards from a search API (app/services/search_chat.py); nothing happens without a key
    from app.services import search_chat

    searched = await search_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if searched is not None:
        return searched

    # First (a coding prompt may mention email words). Antigravity / Claude / Claude Code: their own command lines on the PC (app/services/dev_chat.py)
    coded = await dev_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if coded is not None:
        return coded

    # Email: the Gmail accounts open in the user's browsers (or Google sign-in); see app/services/email_chat.py
    # Terminals, software installs and Windows services (app/services/terminal_chat.py)
    from app.services import terminal_chat

    termed = await terminal_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if termed is not None:
        return termed

    emailed = await email_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if emailed is not None:
        return emailed

    # Files and folders on the PC: drives, folders, search, send to chat, ZIP, copy/move/rename/delete
    # Apps on the PC by their names in its app list: open, arrange windows, what is installed / running (app_chat.py)
    from app.services import ui_loop

    looped = await ui_loop.handle(
        db, user, device_id, text, conv, source or "mobile"
    )  # "use <app> to ...": read the screen, act, check
    if looped is not None:
        return looped
    from app.services import app_chat

    apped = await app_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if apped is not None:
        return apped

    filed = await file_chat.handle(db, user, device_id, text, conv, source or "mobile")
    if filed is not None:
        return filed

    # Requests with an exact, tested action (VS Code extensions, a site in the profile in use, system info...)
    # skip the AI: it is slower and less reliable at them. See app/services/direct_tools.py.
    direct = direct_tools.direct_plan(text, device_state_service.get_state(db, device_id), user.email)
    if isinstance(direct, dict):  # a registry call that may need a choice first (which browser / profile)
        return await orchestrator.run_calls(db, user, device_id, text, [direct], conv, source)
    if direct is not None:
        result = {"type": "plan", "plan": direct[1]}
    else:
        # AI Brain: the model picks tools from the registry (it never writes the script that runs).
        # Blocking (network calls to the AI): keep it off the event loop so WebSocket keep-alives still flow.
        planned = tool_planner.in_app_call(text)  # "10+2*5 (in Calculator)": a sure thing, no AI needed
        if planned is None:
            from app.services import openai_client

            openai_client.current_conversation.set(
                conv.id if conv else None
            )  # the tokens/cost of this chat's model calls are added up per conversation
            openai_client.current_user.set(user.id)
            planned = await run_in_threadpool(tool_planner.plan, db, user.id, text, extra_context)
        failure = None
        if planned is None or planned["type"] == "failed":
            failure = planned
            planned = tool_planner.fallback(text)
        if planned is None:
            return await _not_understood(
                db, user, device_id, text, conv, (failure or {}).get("code"), (failure or {}).get("reason")
            )
        if planned["type"] == "answer":
            return await orchestrator.answer(db, user, device_id, text, planned["text"], conv)
        if planned["type"] in ("unsupported", "unsafe"):
            alt = planned.get("alternative_tool")
            reason = planned["reason"] + (f' I can use "{alt}" instead if that helps.' if alt else "")
            if planned["type"] == "unsafe":
                permission_service.log_audit(
                    db,
                    user.id,
                    "understanding_refused_unsafe",
                    result="blocked",
                    device_id=device_id,
                    detail="from planner",
                )
            return await orchestrator.cannot(
                db,
                user,
                device_id,
                text,
                reason,
                conv,
                "UNSAFE_REQUEST" if planned["type"] == "unsafe" else "UNSUPPORTED_REQUEST",
            )
        if planned["type"] == "calls":
            return await orchestrator.run_calls(
                db, user, device_id, text, planned["calls"], conv, source, agent=planned.get("agent")
            )
        result = {
            "type": "clarification",
            "intent": "clarify",
            "question": planned["question"],
            "options": planned["options"] or ["Try saying it with the app, file or website you mean"],
        }

    if result["type"] == "clarification":
        new_command = Command(
            user_id=user.id,
            device_id=device_id,
            command=text,
            status="clarification_needed",
            conversation_id=conv.id if conv else None,
            execution_plan=json.dumps(
                {
                    "type": "clarification",
                    "intent": result["intent"],
                    "options": result["options"],
                }
            ),
        )
        db.add(new_command)
        db.commit()
        db.refresh(new_command)
        if conv:
            ask = result.get("question") or ("I need a little more detail. " + " / ".join(result["options"][:3]))
            msg = conversation_service.add_message(
                db, conv, "assistant", ask, "text", new_command.id, {"options": result["options"]}
            )
            await conversation_service.push_message(db, user.id, msg, new_command.status)
        await manager.send_to_device(
            build_message(
                "clarification",
                {
                    "command_id": new_command.id,
                    "intent": result["intent"],
                    "options": result["options"],
                    "question": result.get("question"),
                },
                task_id=str(new_command.id),
            ),
            device_id,
        )
        return new_command

    plan = result["plan"]

    # "What OS/RAM/apps do I have" doesn't need a round trip to the desktop: the agent already pushed a
    # discovery snapshot on startup (see neurodesk_desktop main.dart _pushSystemInventory), so answer from
    # that. This is the one path that deliberately skips the Permission Engine: reading back our own
    # cached, already-known system facts is safe by construction.
    if plan.get("tool") == "system" and plan.get("action") == "info" and not plan.get("powershell_command"):
        if not db.query(SystemInventory).filter(SystemInventory.device_id == device_id).first():
            # nothing stored about this PC yet: ask the PC itself instead of sending an empty plan
            plan = quick_actions._ACTIONS["sys_info"][4]({})[1]

    if plan.get("tool") == "system" and plan.get("action") == "info" and not plan.get("powershell_command"):
        pending_command = Command(
            user_id=user.id,
            device_id=device_id,
            command=text,
            status="pending",
            conversation_id=conv.id if conv else None,
            execution_plan=json.dumps(plan),
        )
        db.add(pending_command)
        db.commit()
        db.refresh(pending_command)
        db.add(TaskExecution(command_id=pending_command.id, status="pending"))
        db.commit()
        if conv:
            task_msg = conversation_service.add_task_message(db, conv, pending_command, source)
            await conversation_service.push_message(db, user.id, task_msg, pending_command.status)
        await emit_event(db, pending_command, "task_created", "Task created")

        answered = await _try_answer_from_inventory(db, user.id, device_id, pending_command)
        if answered:
            return pending_command

    # A plan with nothing to run would only fail on the PC with a confusing message: say so here instead.
    steps = plan.get("step_details") or []
    runnable_types = {"media_action", "file_send", "file_fetch", "open_app", "close_app", "browser_open"}
    if (
        not plan.get("powershell_command")
        and plan.get("agent_type", "powershell") not in runnable_types
        and len(steps) <= 1
    ):
        return await _not_understood(db, user, device_id, text, conv)

    # Every tool execution, chat-originated or otherwise, goes through the same Permission Engine gate
    # (which also creates the Notification row). See app/services/dispatch_service.py.
    command = await create_and_dispatch(
        db, user, device_id, text, plan, source=source, conversation_id=conv.id if conv else None
    )
    step_service.record(db, command)
    return command


STOP_WORDS = re.compile(
    r"^\s*(?:please\s+)?(?:stop|cancel|abort|halt|emergency\s+stop)(?:\s+(?:it|that|this|now|everything|all|the\s+task|the\s+current\s+task|what\s+you(?:'re|\s+are)\s+doing))?\s*[.!]*\s*$",
    re.I,
)


async def _stop_from_chat(db: Session, user: User, device_id: int, text: str, conv) -> Command:
    ids = await stop_device(db, device_id)
    permission_service.log_audit(
        db,
        user.id,
        "emergency_stop",
        result="allowed",
        device_id=device_id,
        detail=f"from chat; cancelled_commands={ids}",
    )
    output = "Task stopped." if ids else "Nothing was running, so there was nothing to stop."
    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=text,
        status="completed",
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps({"tool": "system", "action": "stop", "target": "tasks"}),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    db.add(TaskExecution(command_id=command.id, status="completed", result=output, ended_at=datetime.utcnow()))
    db.commit()
    if conv:
        msg = conversation_service.add_task_message(db, conv, command)
        await conversation_service.push_message(db, user.id, msg, command.status)
    await emit_event(db, command, "completed", output)
    await finish_in_conversation(db, command, "completed", output)
    await manager.send_to_device(
        build_message(
            "task.result", {"command_id": command.id, "status": "completed", "output": output}, task_id=str(command.id)
        ),
        device_id,
    )
    return command


_NOT_UNDERSTOOD = {
    "ai_unavailable": 'My language understanding is not available right now, so I could only handle simple requests such as "open Chrome". Please try again in a moment.',
    "ai_busy": 'The AI service is busy (usage limit reached for the moment), so I could only handle simple requests such as "open Chrome". Please try again in a minute.',
    "ai_slow": 'The AI service did not answer in time, so I could only handle simple requests such as "open Chrome". Please send it again.',
    "ai_no_credit": 'The AI account has no credit left, so I could only handle simple requests such as "open Chrome". The server owner needs to add OpenAI credit.',
    "ai_bad_key": 'The AI service rejected the server\'s API key, so I could only handle simple requests such as "open Chrome". The server owner needs to update the key.',
    "ai_bad_model": 'The configured AI model is not available to the server\'s OpenAI account, so I could only handle simple requests such as "open Chrome". The server owner needs to check OPENAI_MODEL.',
    "ai_network": 'I could not reach the AI service, so I could only handle simple requests such as "open Chrome". Please try again in a moment.',
    "unparseable": "I couldn't read my own plan for that request. Please try again, or say it with the app, file or website you mean.",
    "no_valid_tool": "I don't have a tool on your PC for that request. I can open apps and websites, work with files, run terminal commands, take screenshots and more. Say which of those you mean.",
}


async def _not_understood(
    db: Session, user: User, device_id: int, text: str, conv, code: Optional[str] = None, why: Optional[str] = None
) -> Command:
    code = code or "COMMAND_UNDERSTANDING_FAILED"
    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=text,
        status="failed",
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps(
            {"tool": "general", "action": "refused", "error_code": code, "stage": "understanding"}
        ),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    reason = (
        _NOT_UNDERSTOOD.get(why or "")
        or 'I couldn\'t turn that into something your PC can run. Try saying it another way, for example "open Chrome" or "install the Python extension in VS Code".'
    )
    db.add(TaskExecution(command_id=command.id, status="failed", result=reason, ended_at=datetime.utcnow()))
    db.commit()
    if conv:
        task_msg = conversation_service.add_task_message(db, conv, command)
        await conversation_service.push_message(db, user.id, task_msg, command.status)
    await emit_event(db, command, "failed", "Could not plan this task")
    await finish_in_conversation(db, command, "failed", reason)
    await manager.send_to_device(
        build_message(
            "task.result", {"command_id": command.id, "status": "failed", "output": reason}, task_id=str(command.id)
        ),
        device_id,
    )
    return command


@router.post("/send", response_model=CommandOut)
async def send_command(
    command_in: CommandCreate, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    return await plan_and_dispatch(
        db,
        current_user,
        command_in.device_id,
        command_in.command,
        command_in.source or "",
        command_in.conversation_id,
        client_message_id=command_in.client_message_id,
        tz_offset_minutes=command_in.tz_offset_minutes,
    )


@router.post("/{id}/confirm")
async def confirm_command(
    id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Confirm a destructive command that was awaiting user approval."""
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        plan = {}

    # Confirming is not an approval by itself: the task must have been approved (or need none). Checked before
    # anything changes, so a denied or still-waiting task is left exactly as it was.
    from app.services import execution_guard

    execution_guard.authorize(db, command, plan)
    command.status = "pending"
    db.commit()

    await emit_event(db, command, "permission_granted", "You confirmed this task")
    await send_task(command, plan, db)
    return {"message": "Command confirmed and dispatched"}


@router.post("/{id}/cancel")
async def cancel_command(
    id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Cancel a command (awaiting confirmation, queued or running)."""
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    if command.status in ("completed", "failed", "cancelled", "denied"):
        return {"message": "Command already finished"}
    command.status = "cancelled"
    db.commit()
    await emit_event(db, command, "cancelled", "Stopped by you")
    await finish_in_conversation(db, command, "cancelled", "")
    return {"message": "Command cancelled"}


class CommandStatusUpdate(BaseModel):
    status: str  # running | completed | failed | cancelled
    output: str = ""
    exit_code: int = 0


@router.put("/{id}/status")
async def update_command_status(
    id: int,
    update: CommandStatusUpdate,
    db: Session = Depends(get_db),
    actor: tuple = Depends(get_user_or_device_owner),
):
    """Called by the desktop agent to update execution status (signed in, or with the PC's own credential)."""
    current_user, own_device = actor
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if command is not None and own_device is not None and command.device_id != own_device:
        command = None  # a PC may only report on its own tasks
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    if command.status in ("cancelled", "denied") and update.status != command.status:
        # stopped by the user (or blocked) before the PC answered: a late report must not revive it,
        # or start the steps that were meant to follow it
        return {"message": f"Command already {command.status}"}

    command.status = update.status
    db.commit()

    # Update TaskExecution
    exec_record = db.query(TaskExecution).filter(TaskExecution.command_id == id).first()
    stored = update.output
    if '"image_base64"' in stored:  # the picture the AI looked at is used for its next step, never kept
        from app.services import ui_loop

        stored = ui_loop.without_picture(stored)
    if exec_record:
        exec_record.status = update.status
        exec_record.result = stored
        if update.status in ("completed", "failed", "cancelled"):
            exec_record.ended_at = datetime.utcnow()
        db.commit()

    # Store in history when done
    if update.status in ("completed", "failed"):
        history = CommandHistory(command_id=id, result=stored)
        db.add(history)
        db.commit()
        record_outcome(db, command, update.status)

    if update.status == "running":
        step_service.update(db, command, "running")
        await emit_event(db, command, "running", "Running on your PC")
    elif update.status in ("completed", "failed", "cancelled"):
        done_text = {"completed": "Finished", "failed": "Failed", "cancelled": "Stopped"}[update.status]
        await emit_event(db, command, update.status, done_text)
        await finish_in_conversation(db, command, update.status, update.output)

    shown_output = update.output
    if (
        '"agent_type": "browser_mail"' in (command.execution_plan or "")
        or '"agent_type": "dev_app"' in (command.execution_plan or "")
        or '"agent_type": "file_op"' in (command.execution_plan or "")
        or '"agent_type": "browser_op"' in (command.execution_plan or "")
        or '"agent_type": "app_op"' in (command.execution_plan or "")
        or '"agent_type": "terminal_op"' in (command.execution_plan or "")
    ):
        # raw email data from the browser: the chat gets the summary / draft built from it, not the JSON
        try:
            parsed = json.loads(update.output or "{}")
            shown_output = "" if parsed.get("ok") else str(parsed.get("error") or "")
        except (ValueError, AttributeError):
            shown_output = ""
    if update.status in ("completed", "failed") and '"auto_screenshot": true' not in (command.execution_plan or ""):
        # (the screenshot taken automatically after a task is part of that task: the user is notified about the task itself)
        first = next((l.strip() for l in (shown_output or "").splitlines() if l.strip()), "")
        if update.status == "completed":
            await notify(
                db,
                command.user_id,
                "Task completed",
                command.command[:100],
                kind="task",
                device_id=command.device_id,
                command_id=id,
            )
        else:
            await notify(
                db,
                command.user_id,
                "Task failed",
                "\n".join([command.command[:70], first[:120]]).strip(),
                kind="task",
                device_id=command.device_id,
                command_id=id,
            )

    # Broadcast status back to device channel (mobile is listening)
    await manager.send_to_device(
        build_message(
            "task.result",
            {"command_id": id, "status": update.status, "output": shown_output, "exit_code": update.exit_code},
            task_id=str(id),
        ),
        command.device_id,
    )

    return {"message": "Status updated"}


@router.get("/history", response_model=list[CommandOut])
def get_command_history(
    limit: Optional[int] = None, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    """The user's tasks, newest first (all of them, or the newest `limit`)."""
    q = db.query(Command).filter(Command.user_id == current_user.id).order_by(Command.created_at.desc())
    if limit:
        q = q.limit(max(1, min(limit, 500)))
    return q.all()


@router.get("/{id}/steps")
def get_command_steps(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Every step of the task this command belongs to, in order (a single-step task has one)."""
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    return step_service.steps_of(db, id)


@router.get("/{id}/events")
def get_command_events(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """The step-by-step history of one task, oldest first."""
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    return events_for(db, id)


@router.get("/{id}/result")
def get_command_result(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Status and output of one of the user's tasks."""
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    execution = db.query(TaskExecution).filter(TaskExecution.command_id == id).order_by(TaskExecution.id.desc()).first()

    def iso(d):
        return d.isoformat() + "Z" if d else None

    return {
        "command_id": id,
        "status": command.status,
        "output": (execution.result if execution else None) or "",
        "started_at": iso(command.created_at),
        "ended_at": iso(execution.ended_at) if execution else None,
    }


@router.get("/{id}", response_model=CommandOut)
def get_command(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    return command


@router.delete("/{id}")
def delete_command(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")
    db.delete(command)
    db.commit()
    return {"message": "Command deleted"}


# ---------------------------------------------------------------- live progress and app permission prompts


class ProgressIn(BaseModel):
    text: str


def _own_running(db: Session, id: int, actor: tuple) -> Command:
    current_user, own_device = actor
    command = db.query(Command).filter(Command.id == id, Command.user_id == current_user.id).first()
    if command is not None and own_device is not None and command.device_id != own_device:
        command = None  # a PC may only report on its own tasks
    if command is None:
        raise HTTPException(status_code=404, detail="Command not found")
    return command


@router.post("/{id}/progress")
async def report_progress(
    id: int, body: ProgressIn, db: Session = Depends(get_db), actor: tuple = Depends(get_user_or_device_owner)
):
    """A step inside a long task (e.g. "Claude Code: Edit src/login.tsx"), shown live on both apps and kept in the
    task's history."""
    command = _own_running(db, id, actor)
    text = body.text.strip()[:300]
    if text:
        await emit_event(db, command, "progress", text)
        await manager.send_to_device(
            build_message(
                "task.progress",
                {
                    "command_id": id,
                    "status": command.status,
                    "progress": text,
                    "conversation_id": command.conversation_id,
                },
                task_id=str(id),
            ),
            command.device_id,
        )
    return {"ok": True}


class ExternalPermissionIn(BaseModel):
    app: str
    action: str
    detail: str = ""


@router.post("/{id}/external-permission")
async def external_permission(
    id: int, body: ExternalPermissionIn, db: Session = Depends(get_db), actor: tuple = Depends(get_user_or_device_owner)
):
    """An app NeuroDesk is driving (Claude Code) asks for permission mid-task. The user answers on the phone or the
    desktop (Allow / Deny), within 15 minutes; the app waits and polls GET /permissions/requests/{id}. Allowing
    lets that one action through; it never re-runs the task. Windows (UAC) and other system prompts cannot be
    answered this way."""
    from app.database.models import PermissionRequest

    command = _own_running(db, id, actor)
    if command.status not in ("running", "awaiting_permission"):
        raise HTTPException(status_code=409, detail=f"The task is {command.status}")
    app_name, action = body.app.strip()[:40], body.action.strip()[:80]
    request = PermissionRequest(
        user_id=command.user_id,
        command_id=command.id,
        category="external",
        risk_level="dangerous",
        reason=f"{app_name} wants to use {action}: {body.detail.strip()[:400]}",
        status="pending",
        expires_at=datetime.utcnow() + permission_service.REQUEST_TTL,
    )
    db.add(request)
    command.status = "awaiting_permission"
    db.commit()
    db.refresh(request)
    permission_service.log_audit(
        db,
        command.user_id,
        "external_permission_asked",
        result="asked",
        category="external",
        command_id=command.id,
        device_id=command.device_id,
        detail=request.reason[:300],
    )
    await emit_event(db, command, "permission_requested", f"{app_name} asks to use {action}")
    await notify(
        db,
        command.user_id,
        "Approval needed",
        f"{app_name} wants to use {action}.",
        kind="permission",
        device_id=command.device_id,
        command_id=command.id,
    )
    await manager.send_to_device(
        build_message(
            "permission.request",
            {
                "command_id": command.id,
                "request_id": request.id,
                "command_text": request.reason,
                "category": "external",
                "risk_level": "dangerous",
                "app": app_name,
                "action": action,
                "conversation_id": command.conversation_id,
            },
            task_id=str(command.id),
        ),
        command.device_id,
    )
    return {"request_id": request.id, "expires_at": request.expires_at.isoformat() + "Z"}
