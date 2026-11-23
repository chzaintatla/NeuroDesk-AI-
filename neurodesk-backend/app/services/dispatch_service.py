"""
Single funnel every tool execution goes through, regardless of where the plan
came from: a natural-language chat command (app/api/commands.py, via the AI
Brain), a structured button/API action (app/api/automation.py), or a saved
workflow step (app/api/workflows.py). All three used to build a Command row
and notify the device independently — automation.py and workflows.py never
even called the Permission Engine, so a "close this app" button bypassed
risk scoring and the audit log entirely. This module is the fix: whoever
calls it hands over an already-authenticated user and a plan dict, and gets
back a Command that has been through Permission -> Risk -> dispatch exactly
once, the same way every time.
"""

import json
import logging
import re
from datetime import datetime, timedelta
from sqlalchemy.orm import Session

from app.database.models import Command, TaskExecution, User
from app.services.notify_service import notify
from app.services import conversation_service, device_state_service
from app.services.event_service import emit_event, record_event
from app.security import permission_service
from app.services import permission_events, permission_routing, selection_service
from app.services.execution_guard import ExecutionBlocked
from app.websocket.manager import manager
from app.websocket.protocol import build_message


log = logging.getLogger("neurodesk.dispatch")

# A task issued while the PC was offline is held and re-sent when the PC reconnects, but only for
# this long: running "shut down" an hour later, when the user has forgotten it, would be a surprise.
QUEUE_WINDOW = timedelta(minutes=10)
QUEUED_NOTICE = "Your PC is offline. This task will run automatically when it reconnects (within 10 minutes)."
WAITING = "waiting_for_device"


def _task_message(command: Command, plan: dict) -> dict:
    return build_message(
        "task.execute",
        {"command_id": command.id, "command_text": command.command, "execution_plan": plan, "status": "pending"},
        task_id=str(command.id),
    )


async def send_task(command: Command, plan: dict, db: Session = None) -> bool:
    """Sends a (permitted) task to the device. If no desktop is connected the phone is told the
    task is queued instead of leaving it looking stuck. Returns True if a desktop was online."""
    from app.services import execution_guard, presence_service  # here: presence imports the device state service

    # the last check before anything reaches the PC, whichever way we got here (see services/execution_guard.py)
    if db is not None:
        execution_guard.authorize(db, command, plan)
    else:
        from app.database.db import SessionLocal

        guard_db = SessionLocal()
        try:
            execution_guard.authorize(guard_db, command, plan)
        finally:
            guard_db.close()
    online = manager.has_desktop(command.device_id)
    if online and db is not None and presence_service.is_locked(db, command.device_id):
        # the lock screen is up: hold the task (still "pending") and send it when the PC reports it unlocked
        await manager.send_to_device(
            build_message(
                "task.result",
                {"command_id": command.id, "status": "queued", "output": presence_service.LOCKED_NOTICE},
                task_id=str(command.id),
            ),
            command.device_id,
        )
        await emit_event(db, command, "waiting_unlock", "Your PC is locked: waiting until you unlock it")
        return False
    await manager.send_to_device(_task_message(command, plan), command.device_id)
    if not online and db is not None and command.status == "pending":
        # WAITING_FOR_DEVICE -> (PC reconnects) QUEUED -> running -> completed
        command.status = WAITING
        db.commit()
    if not online:
        await manager.send_to_device(
            build_message(
                "task.result",
                {"command_id": command.id, "status": "queued", "output": QUEUED_NOTICE},
                task_id=str(command.id),
            ),
            command.device_id,
        )
    if db is not None:
        if online:
            await emit_event(db, command, "sent", "Sent to your PC")
        else:
            await emit_event(db, command, "queued", "Your PC is offline: queued")
    return online


async def redeliver_pending(db: Session, device_id: int, websocket) -> int:
    """Called when a desktop (re)connects: hand it the tasks it missed while offline, oldest
    first, and close out anything too old to still make sense. Returns how many were re-sent."""
    now = datetime.utcnow()
    pending = (
        db.query(Command)
        .filter(Command.device_id == device_id, Command.status.in_(("pending", WAITING)))
        .order_by(Command.id.asc())
        .all()
    )
    sent = 0
    for command in pending:
        age = now - (command.created_at or now)
        if age > QUEUE_WINDOW:
            command.status = "failed"
            record_event(db, command, "failed", "The PC was offline for too long")
            execution = db.query(TaskExecution).filter(TaskExecution.command_id == command.id).first()
            if execution:
                execution.status = "failed"
                execution.result = (
                    "Your PC was offline or locked for too long, so this task did not run. Please send it again."
                )
                execution.ended_at = now
            continue
        try:
            plan = json.loads(command.execution_plan or "{}")
        except Exception:
            plan = {}
        from app.services import execution_guard

        blocked = execution_guard.check(db, command, plan)
        if blocked == "APPROVAL_EXPIRED":
            # approved, but the PC was away so long that the approval no longer counts: say so, never run it late
            command.status = "failed"
            record_event(db, command, "failed", "The approval expired while your PC was away")
            execution = db.query(TaskExecution).filter(TaskExecution.command_id == command.id).first()
            if execution:
                execution.status = "failed"
                execution.result = (
                    "You approved this, but your PC was away for too long, so it did not run. Please send it again."
                )
                execution.ended_at = now
            continue
        if blocked:  # e.g. still waiting for approval: it is sent when (and only if) the user approves it
            log.info("Not re-sending command %s: %s", command.id, blocked)
            continue
        try:
            await websocket.send_text(json.dumps(_task_message(command, plan)))
            command.status = "queued"
            sent += 1
            await emit_event(db, command, "sent", "Your PC reconnected: sent the task")
        except Exception:
            break
    db.commit()
    if sent:
        log.info("Re-sent %d queued task(s) to device %s", sent, device_id)
    return sent


async def _ask_audience(message: dict, device_id: int, source: str):
    """Approval questions go to the device the task came from: a task typed on the phone is approved
    on the phone, one typed on the PC on the PC. If that device isn't connected the question goes to
    whoever is, so it can never be lost."""
    kinds = {"mobile": ("mobile",), "desktop": ("desktop", "unknown")}.get(source)
    if kinds and manager._of_kind(device_id, *kinds):
        await manager.send_to_kind(message, device_id, *kinds)
    else:
        await manager.send_to_device(message, device_id)


async def create_and_dispatch(
    db: Session,
    user: User,
    device_id: int,
    command_text: str,
    plan: dict,
    source: str = "",
    conversation_id: int = None,
) -> Command:
    """Creates the Command row, runs it through the Permission Engine, and
    either dispatches it, holds it awaiting the user's decision, or denies it
    — mirroring exactly what app/api/commands.py's send_command does for
    chat-originated commands. Also the single place a Notification row gets
    created for a dispatched command, so chat/automation/workflow commands
    all notify the same way instead of each call site deciding for itself."""
    # where the user started this task (kept with the plan: follow-on steps and approvals use it)
    origin = permission_routing.resolve_origin(db, user.id, source=source, conversation_id=conversation_id, plan=plan)
    plan = {**plan, "origin": origin}
    if conversation_id and "screenshot_target" not in plan:
        from app.tools import registry  # here: registry -> quick_actions -> this module

        target = registry.screenshot_target(plan)
        if target is not None:
            plan = {**plan, "screenshot_target": target}  # what to capture once it is done
    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=command_text,
        status="pending",
        execution_plan=json.dumps(plan),
        conversation_id=conversation_id,
    )
    db.add(command)
    db.commit()
    db.refresh(command)

    db.add(TaskExecution(command_id=command.id, status="pending"))
    db.commit()

    if conversation_id:
        conv = conversation_service.get_owned(db, user.id, conversation_id)
        if conv:
            task_msg = conversation_service.add_task_message(db, conv, command, source)
            await conversation_service.push_message(db, user.id, task_msg, command.status)
    await emit_event(db, command, "task_created", "Task created")

    # Permission Engine gate: Authentication (already done by the caller's
    # Depends(get_current_user)) -> Permission -> Risk Analysis -> Execution.
    verdict = permission_service.evaluate(db, user.id, plan, command)

    if verdict["decision"] == "deny":
        command.status = "denied"
        db.commit()
        await emit_event(db, command, "permission_denied", "Blocked by your permission settings")
        await finish_in_conversation(db, command, "denied", "")
        await _ask_audience(
            build_message(
                "permission.response",
                {"command_id": command.id, "decision": "denied", "category": verdict["category"]},
                task_id=str(command.id),
            ),
            device_id,
            source,
        )
    elif verdict["decision"] == "ask":
        command.status = "awaiting_permission"
        db.commit()
        await emit_event(db, command, "permission_requested", "Waiting for your approval")
        request = verdict["request"]
        route = permission_routing.prepare(db, request, command, plan, origin, verdict)
        # the same question, from the same place, is already open: remind about that one instead of asking twice
        earlier = permission_routing.find_duplicate(db, request)
        if earlier is not None:
            await _collapse_duplicate(db, command, request, earlier)
            return command
        if selection_service.get_pref(db, user.id, "permission_notifications") != "off":  # the user can turn these off
            await notify(
                db,
                user.id,
                "Approval needed",
                f"“{request.request_summary or 'A task'}” is waiting for your permission.",
                kind="permission",
                device_id=device_id,
                command_id=command.id,
            )
        # show the approval where the task was started (and keep it pending if that app is not connected)
        await permission_routing.deliver_request(db, request, command, plan, route, {})
    else:
        permission_service.log_audit(
            db,
            user.id,
            "command_dispatched",
            result="allowed",
            category=verdict["category"],
            command_id=command.id,
            device_id=device_id,
        )
        await emit_event(db, command, "permission_granted", "Allowed by your settings")
        try:
            await send_task(command, plan, db)
        except ExecutionBlocked as e:  # the settings changed in the instant between deciding and sending
            command.status = "cancelled"
            db.commit()
            await emit_event(db, command, "execution_blocked", e.detail)
            await finish_in_conversation(db, command, "cancelled", e.detail)

    return command


async def _collapse_duplicate(db: Session, command: Command, request, earlier) -> None:
    """A second identical question while the first is still open would only make two prompts for one decision.
    The new task is closed (it never runs), the first question is shown again, and the chat says so."""
    from app.services import approval_validator, permission_audit

    approval_validator.close_open_requests(db, command.id, "cancelled", f"duplicate of request {earlier.id}")
    permission_audit.record(db, request, "duplicate", detail=f"same as request {earlier.id}")
    command.status = "cancelled"
    db.commit()
    await emit_event(db, command, "duplicate_request", "The same request is already waiting for your approval")
    first = db.query(Command).filter(Command.id == earlier.command_id).first()
    try:
        first_plan = json.loads(first.execution_plan or "{}") if first else {}
    except Exception:
        first_plan = {}
    await finish_in_conversation(
        db,
        command,
        "cancelled",
        "That is already waiting for your approval, so I did not ask twice. Answer the request that is open; it is shown again.",
    )
    if first is not None:
        await permission_routing.deliver_request(db, earlier, first, first_plan, {}, {"reminder": True})


async def finish_in_conversation(db: Session, command: Command, status: str, output: str) -> None:
    """A task ended: put the outcome in its chat, update what we know about the PC, and tell the apps."""
    from app.services import (
        approval_validator,
        browser_chat,
        dev_chat,
        email_chat,
        file_chat,
        orchestrator,
        step_service,
    )  # here: orchestrator imports this module

    if status in ("cancelled", "failed", "interrupted"):
        for closed in approval_validator.close_open_requests(
            db, command.id, "cancelled", f"task {status}"
        ):  # never approves; just closes
            await permission_events.publish(closed, "cancelled", reason=f"task {status}")

    try:
        from app.services import app_inventory_service
        from app.services import terminal_chat

        if await terminal_chat.on_result(db, command, status, output):
            return  # a terminal / software / service step: output, reports and confirmations in the chat
        if await app_inventory_service.on_result(db, command, status, output):
            return  # an app step: the stored app list / running apps updated; reported in the chat if it came from there
        if await email_chat.on_result(db, command, status, output):
            return  # a browser-email step: its result is turned into a summary / draft / sent report there
        if await dev_chat.on_result(db, command, status, output):
            return  # a coding-app step (Antigravity / Claude Code): reported in plain words there
        if await browser_chat.on_result(db, command, status, output):
            return  # a browser step: results, pages, media state reported there
        if await file_chat.on_result(db, command, status, output):
            return  # a file operation: listings, search results, sent files and changes reported there
    except Exception:
        log.exception("browser email result for task %s failed", command.id)
    try:
        step_service.update(db, command, status, orchestrator.tool_result(command, status, output))
    except Exception:
        log.exception("task step update failed")
    try:
        state = device_state_service.apply_result(db, command, status, output)
    except Exception:  # a state update must never break reporting a result
        log.exception("device state update failed")
        state = None
    # the outcome first, then whatever follows from it (next step, screenshot), so the chat reads in order
    msg = conversation_service.add_result_message(
        db, command, status, output, orchestrator.tool_result(command, status, output)
    )
    if msg is not None:
        await conversation_service.push_message(db, command.user_id, msg, status)
    if state:
        await manager.send_to_device(
            build_message("device.state", {"device_id": command.device_id, "state": state}), command.device_id
        )
    if msg is None and command.conversation_id and status in ("completed", "failed"):
        return  # already reported once (the PC can send the same result twice)
    if status == "completed":
        await chain_next(db, command, output)
    try:
        await orchestrator.on_task_finished(db, command, status, output)
    except Exception:  # what follows a task must never break reporting the task itself
        log.exception("follow-up after task %s failed", command.id)


_FILE_LINE = re.compile(r"^(?:FILE|ZIP):(.+?)(?:\|\d+)?\s*$", re.M)


async def chain_next(db: Session, command: Command, output: str) -> None:
    """A task that produced a file to hand over (a screenshot) sends it to the chat next, once."""
    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        return
    if not plan.get("then_send_file"):
        return
    m = _FILE_LINE.search(output or "")
    if not m:
        return
    from app.services.orchestrator import _already_chained

    if _already_chained(db, command.id):
        return  # already sent (the PC reported the result twice)
    from app.api import quick_actions  # here, not at the top: quick_actions imports this module

    label, next_plan = quick_actions._ACTIONS["file_send"][4]({"path": m.group(1).strip()})
    next_plan["chained_from"] = command.id
    next_plan["chained_from_allowed"] = True  # part of a task the user already allowed
    user = db.query(User).filter(User.id == command.user_id).first()
    if user:
        await create_and_dispatch(
            db, user, command.device_id, label, next_plan, source="mobile", conversation_id=command.conversation_id
        )


ACTIVE = ("pending", "awaiting_permission", "running", "queued", "confirm_required", WAITING, "clarification_needed")


async def cancel_active(db: Session, device_id: int) -> list:
    """Cancels what is queued or running on this PC, including a screen-reading loop's next step, without latching Emergency Stop."""
    from app.services import ui_loop

    cancelled = db.query(Command).filter(Command.device_id == device_id, Command.status.in_(ACTIVE)).all()
    for c in cancelled:
        c.status = "cancelled"
        try:
            purpose = json.loads(c.execution_plan or "{}").get("purpose")
        except (ValueError, AttributeError):
            purpose = None
        if isinstance(purpose, dict) and purpose.get("kind") == "ui_loop":
            ui_loop.cancel(c.conversation_id)
    db.commit()
    for c in cancelled:
        await emit_event(db, c, "cancelled", "Stopped by you")
        await finish_in_conversation(db, c, "cancelled", "")
    return [c.id for c in cancelled]


async def stop_device(db: Session, device_id: int) -> list:
    """Emergency stop: cancel everything queued or running on this PC and tell its agent to stop."""
    ids = await cancel_active(db, device_id)
    await manager.send_to_device(
        build_message("agent.stop", {"reason": "user_requested", "cancelled_command_ids": ids}), device_id
    )
    return ids


async def mark_interrupted(db: Session, device_id: int) -> list:
    """The PC's connection dropped: tasks it was running are shown as interrupted (not silently "running"
    forever). They are not re-run on reconnect, so nothing happens twice; if the PC still finishes one and
    reports it, that report replaces this status as usual."""

    running = db.query(Command).filter(Command.device_id == device_id, Command.status == "running").all()
    for command in running:
        command.status = "interrupted"
        db.commit()
        await emit_event(db, command, "interrupted", "The PC disconnected while this was running")
        card = (
            db.query(conversation_service.Message)
            .filter(conversation_service.Message.command_id == command.id)
            .order_by(conversation_service.Message.id.asc())
            .first()
        )
        if card is not None:
            await conversation_service.push_message(db, command.user_id, card, "interrupted")
    return [c.id for c in running]
