import json
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device, Command, AutomationTask, Notification, TaskExecution
from app.schemas.master_schemas import DesktopAppAction, DesktopMouseAction, DesktopKeyboardAction, BrowserOpen, BrowserLogin, BrowserForm
from app.services.ai_service import generate_execution_plan
from app.websocket.manager import manager

router = APIRouter(prefix="/automation", tags=["Automation"])

async def _queue_task(user: User, device_id: int, command_text: str, task_type: str, db: Session):
    device = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=command_text,
        status="pending",
        execution_plan=generate_execution_plan(command_text)
    )
    db.add(command)
    db.commit()
    db.refresh(command)

    task = AutomationTask(command_id=command.id, task_type=task_type, status="pending")
    execution = TaskExecution(command_id=command.id, status="pending")
    notification = Notification(
        user_id=user.id,
        message=f"Automation task queued: {task_type}",
        is_read=0
    )
    db.add(task)
    db.add(execution)
    db.add(notification)
    db.commit()

    await manager.send_personal_message(
        json.dumps({
            "event": "automation_task",
            "device_id": device_id,
            "command_id": command.id,
            "task_type": task_type,
            "status": "pending"
        }),
        device_id
    )

    return {"status": "queued", "command_id": command.id, "task_type": task_type}

@router.post("/desktop/open-app")
async def open_app(action: DesktopAppAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Open application {action.app_name}", "desktop_open_app", db)

@router.post("/desktop/close-app")
async def close_app(action: DesktopAppAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Close application {action.app_name}", "desktop_close_app", db)

@router.post("/desktop/mouse-action")
async def mouse_action(action: DesktopMouseAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Mouse action {action.action} at {action.x},{action.y}", "desktop_mouse_action", db)

@router.post("/desktop/keyboard-action")
async def keyboard_action(action: DesktopKeyboardAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Keyboard input: {action.text}", "desktop_keyboard_action", db)

@router.post("/browser/open")
async def browser_open(action: BrowserOpen, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Open browser to {action.url}", "browser_open", db)

@router.post("/browser/login")
async def browser_login(action: BrowserLogin, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Login to {action.url} with username {action.username}", "browser_login", db)

@router.post("/browser/fill-form")
async def browser_fill_form(action: BrowserForm, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return await _queue_task(user, action.device_id, f"Fill form on {action.url} with {action.form_data}", "browser_fill_form", db)
