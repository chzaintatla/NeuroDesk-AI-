from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device, Command, Notification
from app.schemas.master_schemas import SystemCommand
from app.services.ai_service import generate_execution_plan
import psutil

router = APIRouter(prefix="/system", tags=["System"])

@router.get("/cpu")
def get_cpu(user: User = Depends(get_current_user)):
    return {"cpu_usage": f"{psutil.cpu_percent(interval=0.5)}%"}

@router.get("/memory")
def get_memory(user: User = Depends(get_current_user)):
    mem = psutil.virtual_memory()
    return {"memory_usage": f"{round(mem.used / 1024 ** 3, 1)}GB/{round(mem.total / 1024 ** 3, 1)}GB"}

@router.post("/run-command")
def run_command(cmd: SystemCommand, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    device = db.query(Device).filter(Device.id == cmd.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    command = Command(
        user_id=user.id,
        device_id=cmd.device_id,
        command=cmd.command,
        status="pending",
        execution_plan=generate_execution_plan(cmd.command)
    )
    db.add(command)
    notification = Notification(user_id=user.id, message=f"System command queued for {device.device_name}", is_read=0)
    db.add(notification)
    db.commit()
    db.refresh(command)
    return {"status": "queued", "command_id": command.id, "command": cmd.command}
