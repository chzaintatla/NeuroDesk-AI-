import json
from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.database.models import User, Command, Device, Notification, TaskExecution, CommandHistory
from app.schemas.command_schema import CommandCreate, CommandOut
from app.services.ai_service import generate_execution_plan
from app.websocket.manager import manager

router = APIRouter(prefix="/commands", tags=["Commands"])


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

    execution_plan = generate_execution_plan(command_in.command)

    new_command = Command(
        user_id=current_user.id,
        device_id=command_in.device_id,
        command=command_in.command,
        status="pending",
        execution_plan=execution_plan
    )
    db.add(new_command)
    db.commit()
    db.refresh(new_command)

    execution = TaskExecution(command_id=new_command.id, status="pending")
    db.add(execution)
    notification = Notification(
        user_id=current_user.id,
        message=f"Command queued for {device.device_name}: {command_in.command[:50]}",
        is_read=0
    )
    db.add(notification)
    db.commit()

    # Parse plan to extract the powershell command for the desktop agent
    try:
        plan = json.loads(execution_plan)
    except Exception:
        plan = {"tool": "general", "action": "execute", "target": command_in.command, "powershell_command": ""}

    requires_confirmation = plan.get("requires_confirmation", False)

    if requires_confirmation:
        # Don't send to desktop yet — ask mobile user to confirm first
        new_command.status = "awaiting_confirmation"
        db.commit()
        await manager.send_to_device(
            {
                "event": "confirm_required",
                "command_id": new_command.id,
                "command_text": command_in.command,
                "execution_plan": plan,
            },
            command_in.device_id
        )
    else:
        await manager.send_to_device(
            {
                "event": "new_command",
                "command_id": new_command.id,
                "command_text": command_in.command,
                "execution_plan": plan,
                "status": "pending",
            },
            command_in.device_id
        )

    return new_command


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

    await manager.send_to_device(
        {
            "event": "new_command",
            "command_id": command.id,
            "command_text": command.command,
            "execution_plan": plan,
            "status": "pending",
        },
        command.device_id
    )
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

    # Broadcast status back to device channel (mobile is listening)
    await manager.send_to_device(
        {
            "event": "command_result",
            "command_id": id,
            "status": update.status,
            "output": update.output,
            "exit_code": update.exit_code,
        },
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
