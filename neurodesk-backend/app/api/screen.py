from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device
from app.schemas.master_schemas import ScreenCapture, ScreenOCR
from app.services.dispatch_service import create_and_dispatch
from app.tools import registry

router = APIRouter(prefix="/screen", tags=["Screen"])


@router.post("/capture")
async def capture_screen(data: ScreenCapture, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Screenshot of the PC's screen, through the same registry template, permission check and queue as the chat."""
    device = db.query(Device).filter(Device.id == data.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    label, plan = registry.build("screenshot.desktop", {})
    command = await create_and_dispatch(db, user, device.id, label, plan)
    return {"status": command.status, "command_id": command.id}


@router.post("/read-text")
def read_text(data: ScreenOCR, user: User = Depends(get_current_user)):
    # Reading text off the screen (OCR) is not built yet. Saying so beats queueing a task that can never run.
    raise HTTPException(status_code=501, detail="Reading text from the screen is not available yet.")


@router.get("/status")
def screen_status(user: User = Depends(get_current_user)):
    return {"status": "active"}
