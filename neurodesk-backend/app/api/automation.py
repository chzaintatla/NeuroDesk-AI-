from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device
from app.schemas.master_schemas import (
    DesktopAppAction,
    DesktopMouseAction,
    DesktopKeyboardAction,
    BrowserOpen,
    BrowserLogin,
    BrowserForm,
)
from app.api import quick_actions
from app.services.dispatch_service import create_and_dispatch
from app.tools import registry

router = APIRouter(prefix="/automation", tags=["Automation"])


def _tool(name: str, args: dict):
    """A Tool Registry template: the values are validated and never pasted into a script as code."""
    try:
        return registry.build(name, args)
    except registry.ToolError as exc:
        raise HTTPException(status_code=400, detail=exc.message)


async def _queue_task(user: User, device_id: int, command_text: str, task_type: str, plan: dict, db: Session):
    """Structured button/API actions build their own plan directly (no LLM
    round trip needed — the caller already knows exactly what it wants) but
    still go through the same Permission Engine gate as a chat command. See
    app/services/dispatch_service.py (which also creates the Notification row)."""
    device = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    command = await create_and_dispatch(db, user, device_id, command_text, plan)
    return {"status": command.status, "command_id": command.id, "task_type": task_type}


@router.post("/desktop/open-app")
async def open_app(action: DesktopAppAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    label, plan = _tool("app.open", {"name": action.app_name})
    return await _queue_task(user, action.device_id, label, "desktop_open_app", plan, db)


@router.post("/desktop/close-app")
async def close_app(action: DesktopAppAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    label, plan = _tool("app.close", {"name": action.app_name})
    return await _queue_task(user, action.device_id, label, "desktop_close_app", plan, db)


@router.post("/desktop/mouse-action")
async def mouse_action(
    action: DesktopMouseAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    plan = {
        "tool": "gui",
        "action": "mouse",
        "target": f"{action.action}@{action.x},{action.y}",
        "params": {"mouse_action": action.action, "x": action.x, "y": action.y},
        "powershell_command": "",
        "requires_confirmation": False,
    }
    return await _queue_task(
        user,
        action.device_id,
        f"Mouse action {action.action} at {action.x},{action.y}",
        "desktop_mouse_action",
        plan,
        db,
    )


@router.post("/desktop/keyboard-action")
async def keyboard_action(
    action: DesktopKeyboardAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    plan = {
        "tool": "gui",
        "action": "keyboard",
        "target": action.text,
        "params": {"text": action.text},
        "powershell_command": "",
        "requires_confirmation": False,
    }
    return await _queue_task(
        user, action.device_id, f"Keyboard input: {action.text}", "desktop_keyboard_action", plan, db
    )


@router.post("/browser/open")
async def browser_open(action: BrowserOpen, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    label, plan = quick_actions._open_url({"url": action.url})  # validated URL, opened in the default browser
    return await _queue_task(user, action.device_id, label, "browser_open", plan, db)


@router.post("/browser/login")
async def browser_login(action: BrowserLogin, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    # Deliberately NOT storing action.password: the plan gets persisted into
    # Command.execution_plan and relayed over WS, and there's no credential
    # vault yet (plan section 21 — prefer official OAuth/API login, never
    # push raw passwords through the automation pipeline). Automated login
    # isn't implemented in the agent's browser tool yet either; this is
    # scaffolding for when it is, not a working feature today.
    plan = {
        "tool": "browser",
        "action": "login",
        "target": action.url,
        "params": {"username": action.username},
        "powershell_command": "",
        "requires_confirmation": True,
    }
    return await _queue_task(
        user, action.device_id, f"Login to {action.url} with username {action.username}", "browser_login", plan, db
    )


@router.post("/browser/fill-form")
async def browser_fill_form(action: BrowserForm, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    plan = {
        "tool": "browser",
        "action": "form",
        "target": action.url,
        "params": {"form_data": action.form_data},
        "powershell_command": "",
        "requires_confirmation": False,
    }
    return await _queue_task(
        user, action.device_id, f"Fill form on {action.url} with {action.form_data}", "browser_fill_form", plan, db
    )
