import json
from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from fastapi.concurrency import run_in_threadpool
from pydantic import BaseModel
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.database.models import User, Command, Device, TaskExecution, CommandHistory, SystemInventory
from app.schemas.command_schema import CommandCreate, CommandOut
from app.agents.langchain_agent import run_agent_loop
from app.services.dispatch_service import create_and_dispatch, send_task
from app.services.notify_service import notify
from app.services.learning_service import record_outcome
from app.websocket.manager import manager
from app.websocket.protocol import build_message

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

    await manager.send_to_device(
        build_message("task.result", {"command_id": command.id, "status": "completed", "output": answer},
                      task_id=str(command.id)),
        device_id,
    )
    return True


@router.post("/send", response_model=CommandOut)
async def send_command(
    command_in: CommandCreate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user)
):
    device = db.query(Device).filter(
        Device.id == command_in.device_id,
        Device.user_id == current_user.id
    ).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    # AI Brain: intent detection -> (clarify, or) context -> plan -> tool selection.
    # Blocking (network calls to the AI): keep it off the event loop so WebSocket keep-alives still flow.
    result = await run_in_threadpool(run_agent_loop, db, current_user.id, command_in.command)

    if result["type"] == "clarification":
        new_command = Command(
            user_id=current_user.id,
            device_id=command_in.device_id,
            command=command_in.command,
            status="clarification_needed",
            execution_plan=json.dumps({
                "type": "clarification",
                "intent": result["intent"],
                "options": result["options"],
            }),
        )
        db.add(new_command)
        db.commit()
        db.refresh(new_command)
        await manager.send_to_device(
            build_message(
                "clarification",
                {"command_id": new_command.id, "intent": result["intent"], "options": result["options"]},
                task_id=str(new_command.id),
            ),
            command_in.device_id,
        )
        return new_command

    plan = result["plan"]

    # "What OS/RAM/apps do I have" doesn't need a round trip to the desktop —
    # the agent already pushed a discovery snapshot on startup (see
    # neurodesk_desktop main.dart _pushSystemInventory), so answer from that
    # instead of waking the device for something we already know. Per the
    # plan's own guidance: don't send/fetch more than the user actually asked
    # for, and don't make the agent do work the backend can already answer.
    # This is the one path that deliberately skips the Permission Engine —
    # reading back our own cached, already-known system facts is safe by
    # construction, not something that needs a risk check.
    if plan.get("tool") == "system" and plan.get("action") == "info":
        pending_command = Command(
            user_id=current_user.id,
            device_id=command_in.device_id,
            command=command_in.command,
            status="pending",
            execution_plan=json.dumps(plan),
        )
        db.add(pending_command)
        db.commit()
        db.refresh(pending_command)
        db.add(TaskExecution(command_id=pending_command.id, status="pending"))
        db.commit()

        answered = await _try_answer_from_inventory(db, current_user.id, command_in.device_id, pending_command)
        if answered:
            return pending_command

    # Every tool execution — chat-originated or otherwise — goes through the
    # same Permission Engine gate (which also creates the Notification row).
    # See app/services/dispatch_service.py.
    return await create_and_dispatch(db, current_user, command_in.device_id, command_in.command, plan, source=command_in.source or "")


@router.post("/{id}/confirm")
async def confirm_command(
    id: int,
    db: Session = Depends(get_db),
):
    """Confirm a destructive command that was awaiting user approval."""
    command = db.query(Command).filter(Command.id == id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        plan = {}

    command.status = "pending"
    db.commit()

    await send_task(command, plan)
    return {"message": "Command confirmed and dispatched"}


@router.post("/{id}/cancel")
async def cancel_command(
    id: int,
    db: Session = Depends(get_db),
):
    """Cancel a command awaiting confirmation."""
    command = db.query(Command).filter(Command.id == id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    command.status = "cancelled"
    db.commit()
    return {"message": "Command cancelled"}


class CommandStatusUpdate(BaseModel):
    status: str          # running | completed | failed | cancelled
    output: str = ""
    exit_code: int = 0


@router.put("/{id}/status")
async def update_command_status(
    id: int,
    update: CommandStatusUpdate,
    db: Session = Depends(get_db),
):
    """Called by the desktop agent to update execution status."""
    command = db.query(Command).filter(Command.id == id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    command.status = update.status
    db.commit()

    # Update TaskExecution
    exec_record = db.query(TaskExecution).filter(TaskExecution.command_id == id).first()
    if exec_record:
        exec_record.status = update.status
        exec_record.result = update.output
        if update.status in ("completed", "failed", "cancelled"):
            exec_record.ended_at = datetime.utcnow()
        db.commit()

    # Store in history when done
    if update.status in ("completed", "failed"):
        history = CommandHistory(command_id=id, result=update.output)
        db.add(history)
        db.commit()
        record_outcome(db, command, update.status)

    if update.status in ("completed", "failed"):
        first = next((l.strip() for l in (update.output or "").splitlines() if l.strip()), "")
        if update.status == "completed":
            await notify(db, command.user_id, "Task completed", command.command[:100], kind="task", device_id=command.device_id, command_id=id)
        else:
            await notify(db, command.user_id, "Task failed", "\n".join([command.command[:70], first[:120]]).strip(), kind="task", device_id=command.device_id, command_id=id)

    # Broadcast status back to device channel (mobile is listening)
    await manager.send_to_device(
        build_message(
            "task.result",
            {"command_id": id, "status": update.status, "output": update.output, "exit_code": update.exit_code},
            task_id=str(id),
        ),
        command.device_id
    )

    return {"message": "Status updated"}


@router.get("/history", response_model=list[CommandOut])
def get_command_history(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return (
        db.query(Command)
        .filter(Command.user_id == current_user.id)
        .order_by(Command.created_at.desc())
        .all()
    )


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
