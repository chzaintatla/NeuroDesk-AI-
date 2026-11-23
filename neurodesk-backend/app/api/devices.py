import json
from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.database.models import User, Device, SystemInventory, InstalledApplication
from app.schemas.device_schema import DeviceCreate, DeviceUpdate, DeviceOut
from app.schemas.system_inventory_schema import SystemInventoryIn, SystemInventoryOut
from app.security import permission_service
from app.services import device_state_service, presence_service, remote_session_service
from app.services.dispatch_service import stop_device
from app.websocket.manager import manager
from app.websocket.protocol import build_message

router = APIRouter(prefix="/devices", tags=["Devices"])


@router.post("/register", response_model=DeviceOut)
def register_device(
    device_in: DeviceCreate, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    from app.services import portal_service  # a subscriber cannot register more PCs than the plan they bought allows

    if portal_service.device_limit_reached(db, current_user):
        raise HTTPException(
            status_code=403, detail="Your plan's device limit is reached. Remove a device or upgrade your plan."
        )
    new_device = Device(
        user_id=current_user.id,
        device_name=device_in.device_name,
        os=device_in.os,
        status="online",
        last_seen=datetime.utcnow(),
    )
    db.add(new_device)
    db.commit()
    db.refresh(new_device)
    return new_device


@router.get("/", response_model=list[DeviceOut])
def get_devices(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return presence_service.refresh(db, db.query(Device).filter(Device.user_id == current_user.id).all())


@router.get("/{id}", response_model=DeviceOut)
def get_device(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    presence_service.refresh(db, [device])
    return device


@router.put("/{id}", response_model=DeviceOut)
def update_device_status(
    id: int, device_update: DeviceUpdate, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    # the status is worked out by the server (presence_service); a client writing one only counts as "seen now"
    device.last_seen = datetime.utcnow()
    db.commit()
    db.refresh(device)
    return device


@router.delete("/{id}")
async def delete_device(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    await remote_session_service.end_for_device(id, "revoked", "This PC was removed from the account.")
    db.delete(device)
    db.commit()
    return {"message": "Device deleted"}


@router.get("/status/all")
def get_devices_status(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    devices = db.query(Device).filter(Device.user_id == current_user.id).all()
    return [{"id": d.id, **presence_service.describe(db, d)} for d in devices]


@router.post("/{id}/stop")
async def emergency_stop(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Emergency Stop: cancel every in-flight/queued command for this device
    and tell the agent to abort whatever it's currently running and drop
    anything still in its queue. Available from both mobile and desktop, per
    the plan — this is the one button that has to work even if everything
    else about the permission/planning pipeline is misbehaving."""
    _get_owned_device(id, db, current_user)

    cancelled_ids = await stop_device(db, id)

    permission_service.log_audit(
        db,
        current_user.id,
        "emergency_stop",
        result="allowed",
        device_id=id,
        detail=f"cancelled_commands={cancelled_ids}",
    )

    return {"status": "stopped", "cancelled_command_ids": cancelled_ids}


@router.post("/{id}/resume")
async def resume_agent(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Clears the Emergency Stop on the agent so it accepts new commands again."""
    _get_owned_device(id, db, current_user)

    permission_service.log_audit(db, current_user.id, "agent_resume", result="allowed", device_id=id)

    await manager.send_to_device(build_message("agent.resume", {}), id)
    return {"status": "resumed"}


def _get_owned_device(id: int, db: Session, current_user: User) -> Device:
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    return device


@router.put("/{id}/inventory", response_model=SystemInventoryOut)
def submit_inventory(
    id: int,
    inventory: SystemInventoryIn,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    """Pushed by the desktop app after it runs a system-discovery pass against
    the local agent (GET /system/discover on the Python agent). Upserts the
    single inventory row for this device and replaces its installed-app list."""
    _get_owned_device(id, db, current_user)

    row = db.query(SystemInventory).filter(SystemInventory.device_id == id).first()
    if not row:
        row = SystemInventory(device_id=id)
        db.add(row)

    row.os_name = inventory.os_name
    row.os_version = inventory.os_version
    row.architecture = inventory.architecture
    row.hostname = inventory.hostname
    row.cpu_count = inventory.cpu_count
    row.memory_total_gb = str(inventory.memory_total_gb) if inventory.memory_total_gb is not None else None
    row.disk_total_gb = str(inventory.disk_total_gb) if inventory.disk_total_gb is not None else None
    row.terminals = json.dumps(inventory.terminals)
    row.updated_at = datetime.utcnow()
    db.commit()
    db.refresh(row)

    # The app list itself comes from the agent's app discovery (POST /devices/{id}/applications/discover), with
    # versions, publishers and how to open each app; this older snapshot only has names, so it never replaces it.
    if (
        not db.query(InstalledApplication)
        .filter(InstalledApplication.device_id == id, InstalledApplication.app_id.isnot(None))
        .first()
    ):
        db.query(InstalledApplication).filter(InstalledApplication.device_id == id).delete()
        for name in inventory.installed_applications[:500]:
            db.add(InstalledApplication(device_id=id, name=name))
        db.commit()

    return _inventory_to_out(row, inventory.installed_applications)


@router.get("/{id}/inventory", response_model=SystemInventoryOut)
def get_inventory(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    _get_owned_device(id, db, current_user)
    row = db.query(SystemInventory).filter(SystemInventory.device_id == id).first()
    if not row:
        raise HTTPException(status_code=404, detail="No inventory recorded for this device yet")
    apps = [a.name for a in db.query(InstalledApplication).filter(InstalledApplication.device_id == id).all()]
    return _inventory_to_out(row, apps)


def _inventory_to_out(row: SystemInventory, apps: list) -> SystemInventoryOut:
    return SystemInventoryOut(
        device_id=row.device_id,
        os_name=row.os_name,
        os_version=row.os_version,
        architecture=row.architecture,
        hostname=row.hostname,
        cpu_count=row.cpu_count,
        memory_total_gb=row.memory_total_gb,
        disk_total_gb=row.disk_total_gb,
        terminals=json.loads(row.terminals) if row.terminals else [],
        installed_applications=apps,
        updated_at=row.updated_at,
    )


_STATE_KEYS = {
    "claude_workspace",
    "active_application",
    "open_applications",
    "workspace",
    "active_window",
    "open_file",
    "terminal",
    "last_folder",
    "last_file",
    "last_url",
}


@router.get("/{id}/state")
def get_device_state(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """What NeuroDesk currently knows about this PC (open apps, active window, last folder...)."""
    _get_owned_device(id, db, current_user)
    return device_state_service.get_state(db, id)


@router.put("/{id}/state")
async def put_device_state(
    id: int, patch: dict, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    """The agent (or an app) reports the PC's state. Only known keys are kept; null removes one."""
    _get_owned_device(id, db, current_user)
    clean = {k: v for k, v in (patch or {}).items() if k in _STATE_KEYS}
    state = device_state_service.merge_state(db, id, clean)
    await manager.send_to_device(build_message("device.state", {"device_id": id, "state": state}), id)
    return state


@router.post("/{id}/rotate-token")
def rotate_device_token(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """A fresh credential for a paired PC; the old one stops working at once."""
    from app.api.pairing import issue_device_token

    device = _get_owned_device(id, db, current_user)
    if device.revoked_at is not None or not device.token_hash:
        raise HTTPException(status_code=409, detail="This PC is not paired. Pair it again with the QR code.")
    token = issue_device_token(db, device)
    permission_service.log_audit(db, current_user.id, "device_token_rotated", result="allowed", device_id=id)
    return {"device_id": id, "device_token": token}


@router.post("/{id}/revoke")
async def revoke_device(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Unpairs a PC: its credential stops working, it is disconnected, and its queued tasks are cancelled.
    It can only come back by pairing again with a new QR code."""
    device = _get_owned_device(id, db, current_user)
    device.token_hash = None
    device.revoked_at = datetime.utcnow()
    device.status = "revoked"
    db.commit()
    await remote_session_service.end_for_device(id, "revoked", "This PC's pairing was revoked.")
    cancelled = await stop_device(db, id)
    await manager.close_kind(id, "desktop", "unknown")
    permission_service.log_audit(
        db, current_user.id, "device_revoked", result="allowed", device_id=id, detail=f"cancelled_commands={cancelled}"
    )
    return {"status": "revoked", "device_id": id}
