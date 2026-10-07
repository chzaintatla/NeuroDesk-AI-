from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device
from app.schemas.master_schemas import SystemCommand
from app.services.dispatch_service import create_and_dispatch
from app.tools import registry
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
async def run_command(cmd: SystemCommand, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Runs a PowerShell command the user typed, as the registry's terminal.execute tool: validated, refused for
    anything that weakens the PC's security, and never run without the user's approval."""
    device = db.query(Device).filter(Device.id == cmd.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    try:
        label, plan = registry.build("terminal.execute", {"command": cmd.command})
    except registry.ToolError as exc:
        raise HTTPException(status_code=400, detail=exc.message)
    command = await create_and_dispatch(db, user, device.id, label, plan)
    return {"status": command.status, "command_id": command.id, "command": cmd.command}
