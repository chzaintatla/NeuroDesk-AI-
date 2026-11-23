"""Is the PC on, and can it act? One answer, kept up to date in every condition and pushed to the phone.

  online   the desktop app is connected and the Windows session is unlocked
  locked   connected, but the PC is on the lock screen: GUI tasks wait until it is unlocked
  offline  nothing connected (switched off, asleep, hibernating, no network, or the app is not running)

The backend decides this itself from the connection, heartbeats and what the PC reports — it never trusts a
status a client once wrote, which is how a switched-off PC used to stay "online" forever. Unlocking is always
done by the user at the PC: NeuroDesk never enters a password or PIN and never bypasses the lock screen.
"""

from datetime import datetime, timedelta
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Device
from app.services import device_state_service
from app.websocket.manager import manager
from app.websocket.protocol import build_message

# no heartbeat for this long while "connected" = the connection is dead even if the socket never said so
STALE_AFTER = timedelta(seconds=90)
LOCKED_NOTICE = "Your PC is locked. This task will run when you unlock it (NeuroDesk cannot unlock it for you)."


def _iso(d: Optional[datetime]) -> Optional[str]:
    return d.isoformat() + "Z" if d else None


def is_locked(db: Session, device_id: int) -> bool:
    return device_state_service.get_state(db, device_id).get("session") == "locked"


def status_of(db: Session, device: Device) -> str:
    if device.revoked_at is not None:
        return "revoked"
    if not manager.has_desktop(device.id):
        return "offline"
    if device.last_seen and datetime.utcnow() - device.last_seen > STALE_AFTER:
        return "offline"
    return "locked" if is_locked(db, device.id) else "online"


def describe(db: Session, device: Device) -> dict:
    state = device_state_service.get_state(db, device.id)
    return {
        "device_id": device.id,
        "status": status_of(db, device),
        "last_seen": _iso(device.last_seen),
        "active_application": state.get("active_application"),
        "agent_version": state.get("agent_version"),
    }


async def _publish(db: Session, device: Device) -> None:
    new = status_of(db, device)
    if device.status != new:
        device.status = new
        db.commit()
    await manager.send_to_device(build_message("device.status", describe(db, device)), device.id)


async def connected(db: Session, device_id: int) -> None:
    device = db.query(Device).filter(Device.id == device_id).first()
    if device:
        device.last_seen = datetime.utcnow()
        db.commit()
        await _publish(db, device)


async def heartbeat(db: Session, device_id: int) -> None:
    device = db.query(Device).filter(Device.id == device_id).first()
    if device:
        device.last_seen = datetime.utcnow()
        db.commit()
        if device.status not in ("online", "locked"):
            await _publish(db, device)


async def disconnected(db: Session, device_id: int) -> None:
    device = db.query(Device).filter(Device.id == device_id).first()
    if device and not manager.has_desktop(device_id):
        await _publish(db, device)


async def session_changed(db: Session, device_id: int, session: str) -> bool:
    """The PC reported its Windows session as "locked" or "unlocked". Returns True when it just got unlocked
    (the caller then sends the tasks that were waiting)."""
    if session not in ("locked", "unlocked"):
        return False
    was_locked = is_locked(db, device_id)
    device_state_service.merge_state(db, device_id, {"session": session})
    device = db.query(Device).filter(Device.id == device_id).first()
    if device:
        device.last_seen = datetime.utcnow()
        db.commit()
        await _publish(db, device)
    return was_locked and session == "unlocked"


def refresh(db: Session, devices: list) -> list:
    """Brings each device's stored status in line with the live answer before it is returned to an app."""
    changed = False
    for d in devices:
        live = status_of(db, d)
        if d.status != live:
            d.status = live
            changed = True
    if changed:
        db.commit()
    return devices
