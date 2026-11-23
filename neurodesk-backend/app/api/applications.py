"""Applications on a paired PC: the stored list, a fresh discovery, running apps, opening an app and arranging its
windows. Every step runs on the PC through the normal task pipeline (permissions, history); the client follows it with
GET /commands/{id}. Only ids are accepted: an app id from the stored list, a window handle and process id from the
PC's own running list — never a path or command."""

import json
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_db, get_current_user
from app.database.models import Device, InstalledApplication, SystemInventory, User
from app.services import app_inventory_service as svc
from app.websocket.manager import manager

router = APIRouter(prefix="/devices", tags=["Applications"])


def _device(db: Session, user: User, device_id: int) -> Device:
    d = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
    if d is None:
        raise HTTPException(status_code=404, detail="Device not found")
    return d


def _online(device_id: int) -> None:
    if not manager.is_device_online(device_id):
        raise HTTPException(
            status_code=409,
            detail={"code": "pc_offline", "message": "The PC is offline. Turn it on and open NeuroDesk on it."},
        )


def _app(db: Session, device_id: int, app_id: str) -> InstalledApplication:
    a = (
        db.query(InstalledApplication)
        .filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id == app_id)
        .first()
    )
    if a is None:
        raise HTTPException(status_code=404, detail="That app is not in this PC's app list. Refresh the list.")
    return a


@router.get("/{device_id}/applications")
def installed(device_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    _device(db, user, device_id)
    return svc.list_state(db, device_id)


@router.post("/{device_id}/applications/discover")
async def discover(device_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    _device(db, user, device_id)
    _online(device_id)
    cmd = await svc.refresh(db, user, device_id)
    return {"command_id": cmd.id, "status": cmd.status}


@router.get("/{device_id}/applications/running")
def running_last(device_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    _device(db, user, device_id)
    inv = db.query(SystemInventory).filter(SystemInventory.device_id == device_id).first()
    return {
        "device_online": manager.is_device_online(device_id),
        "observed_at": inv.running_at.isoformat() + "Z" if inv and inv.running_at else None,
        "running": json.loads(inv.running_json) if inv and inv.running_json else [],
    }


@router.post("/{device_id}/applications/running")
async def running_refresh(device_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    _device(db, user, device_id)
    _online(device_id)
    cmd = await svc.dispatch(db, user, device_id, "running", {}, "See which apps are open on this PC")
    return {"command_id": cmd.id, "status": cmd.status}


@router.get("/{device_id}/applications/{app_id}")
def details(device_id: int, app_id: str, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    _device(db, user, device_id)
    a = svc.app_out(_app(db, device_id, app_id))
    inv = db.query(SystemInventory).filter(SystemInventory.device_id == device_id).first()
    running = json.loads(inv.running_json) if inv and inv.running_json else []
    a["running"] = [g for g in running if g.get("app_id") == app_id]
    a["running_observed_at"] = inv.running_at.isoformat() + "Z" if inv and inv.running_at else None
    return a


class LaunchIn(BaseModel):
    new_instance: bool = False
    path: Optional[str] = Field(None, max_length=1000)  # a folder / file to open in it (VS Code)


@router.post("/{device_id}/applications/{app_id}/launch")
async def launch(
    device_id: int, app_id: str, body: LaunchIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    _device(db, user, device_id)
    a = _app(db, device_id, app_id)
    if not a.launchable:
        raise HTTPException(
            status_code=422,
            detail={"code": "no_launch_target", "message": f"{a.name} has no registered way to be opened."},
        )
    _online(device_id)
    if body.path:
        cmd = await svc.dispatch(
            db, user, device_id, "open_with", {"app_id": app_id, "path": body.path}, f"Open {body.path} in {a.name}"
        )
    else:
        cmd = await svc.dispatch(
            db, user, device_id, "launch", {"app_id": app_id, "new_instance": body.new_instance}, f"Open {a.name}"
        )
    return {"command_id": cmd.id, "status": cmd.status}


class WindowIn(BaseModel):
    hwnd: int = Field(..., gt=0)
    pid: int = Field(..., gt=0)
    action: str
    title: Optional[str] = Field(None, max_length=300)


@router.post("/{device_id}/applications/windows/action")
async def window_action(
    device_id: int, body: WindowIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    _device(db, user, device_id)
    if body.action not in svc.WINDOW_ACTIONS:
        raise HTTPException(status_code=422, detail="Unknown window action")
    _online(device_id)
    what = {
        "focus": "Bring to front",
        "minimize": "Minimize",
        "maximize": "Maximize",
        "restore": "Restore",
        "close": "Close",
    }[body.action]
    cmd = await svc.dispatch(
        db,
        user,
        device_id,
        "window",
        {"hwnd": body.hwnd, "pid": body.pid, "action": body.action},
        f'{what} "{(body.title or "window")[:60]}"',
    )
    return {"command_id": cmd.id, "status": cmd.status}
