from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device, Command, Notification
from app.schemas.master_schemas import ScreenCapture, ScreenOCR
from app.services.ai_service import generate_execution_plan

router = APIRouter(prefix="/screen", tags=["Screen"])

@router.post("/capture")
def capture_screen(data: ScreenCapture, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    device = db.query(Device).filter(Device.id == data.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    command = Command(
        user_id=user.id,
        device_id=data.device_id,
        command="Capture screen",
        status="pending",
        execution_plan=generate_execution_plan("Capture screen")
    )
    db.add(command)
    notification = Notification(user_id=user.id, message="Screen capture requested", is_read=0)
    db.add(notification)
    db.commit()
    db.refresh(command)
    return {"status": "queued", "command_id": command.id}

@router.post("/read-text")
def read_text(data: ScreenOCR, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    device = db.query(Device).filter(Device.id == data.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    command = Command(
        user_id=user.id,
        device_id=data.device_id,
        command="Perform OCR on screen",
        status="pending",
        execution_plan=generate_execution_plan("Perform OCR on screen")
    )
    db.add(command)
    notification = Notification(user_id=user.id, message="Screen OCR requested", is_read=0)
    db.add(notification)
    db.commit()
    db.refresh(command)
    return {"status": "queued", "command_id": command.id}

@router.get("/status")
def screen_status(user: User = Depends(get_current_user)):
    return {"status": "active"}
