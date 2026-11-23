"""The PC's applications on the server: the stored app list (refreshed by the agent), the last look at running apps,
and the app steps sent to the PC (agent_type "app_op": installed / running / launch / open_with / window).

Results arrive like every task result (dispatch_service.finish_in_conversation → on_result here). The list is stored
in installed_applications; a failed refresh keeps the previous list and says it failed."""

import json
import logging
from datetime import datetime, timedelta
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, InstalledApplication, SystemInventory, User
from app.websocket.manager import manager

log = logging.getLogger(__name__)
STALE_AFTER = timedelta(hours=24)
AUTO_REFRESH = (
    True  # find the app list when a PC connects and it is missing / stale (tests of other features turn it off)
)
WINDOW_ACTIONS = ("focus", "minimize", "maximize", "restore", "close")
_ACTION = {
    "installed": "list",
    "running": "list",
    "launch": "open",
    "open_with": "open",
    "window": "focus",
    "outlook_mail": "read",
}
_PENDING = ("pending", "waiting_for_device", "dispatched", "running", "awaiting_permission", "queued")


def _inv(db: Session, device_id: int, create: bool = False) -> Optional[SystemInventory]:
    row = db.query(SystemInventory).filter(SystemInventory.device_id == device_id).first()
    if row is None and create:
        row = SystemInventory(device_id=device_id)
        db.add(row)
        db.flush()
    return row


def app_out(a: InstalledApplication) -> dict:
    d = json.loads(a.details or "{}")
    return {
        "app_id": a.app_id,
        "name": a.name,
        "publisher": a.publisher,
        "version": a.version,
        "install_date": a.install_date,
        "install_location": a.install_location,
        "type": a.app_type,
        "scope": a.scope,
        "source": a.source,
        "category": a.category or "Other",
        "launchable": bool(a.launchable),
        "capabilities": d.get("capabilities") or {},
        "adapter": d.get("adapter"),
        "limitations": d.get("limitations") or [],
        "duplicate_name": bool(d.get("duplicate_name")),
        "icon": None,
        "last_launched_at": a.last_launched_at.isoformat() + "Z" if a.last_launched_at else None,
    }


def list_state(db: Session, device_id: int) -> dict:
    inv = _inv(db, device_id)
    rows = (
        db.query(InstalledApplication)
        .filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id.isnot(None))
        .order_by(InstalledApplication.name)
        .all()
    )
    refreshing = _refreshing(db, inv)
    status = (
        "refreshing" if refreshing else (inv.apps_status if inv and inv.apps_status else ("ready" if rows else "never"))
    )
    if status == "refreshing" and not refreshing:
        status = "ready" if rows else "never"
    return {
        "device_online": manager.is_device_online(device_id),
        "status": status,
        "refreshed_at": inv.apps_refreshed_at.isoformat() + "Z" if inv and inv.apps_refreshed_at else None,
        "stale": bool(inv and inv.apps_refreshed_at and datetime.utcnow() - inv.apps_refreshed_at > STALE_AFTER),
        "error": inv.apps_error if inv and status == "failed" else None,
        "refresh_command_id": inv.apps_command_id if refreshing else None,
        "applications": [app_out(a) for a in rows],
    }


def _refreshing(db, inv) -> bool:
    if not inv or not inv.apps_command_id:
        return False
    c = db.query(Command).filter(Command.id == inv.apps_command_id).first()
    return bool(
        c and c.status in _PENDING and datetime.utcnow() - (c.created_at or datetime.utcnow()) < timedelta(minutes=3)
    )


async def dispatch(
    db: Session,
    user: User,
    device_id: int,
    op: str,
    args: dict,
    label: str,
    conversation_id: Optional[int] = None,
    purpose: Optional[dict] = None,
    source: str = "mobile",
    chained: bool = False,
) -> Command:
    from app.services.dispatch_service import create_and_dispatch

    plan = {
        "agent_type": "app_op",
        "tool": "application",
        "action": "close" if args.get("action") == "close" else _ACTION[op],
        "op": op,
        "args": args,
        "target": label,
        "purpose": purpose or {},
    }
    if chained:
        plan["chained_from_allowed"] = True
    return await create_and_dispatch(db, user, device_id, label, plan, source, conversation_id)


async def refresh(db: Session, user: User, device_id: int, source: str = "mobile") -> Command:
    """One discovery at a time per PC: a second request while one runs gets the same task."""
    inv = _inv(db, device_id, create=True)
    if _refreshing(db, inv):
        return db.query(Command).filter(Command.id == inv.apps_command_id).first()
    cmd = await dispatch(db, user, device_id, "installed", {}, "Find the apps installed on this PC", source=source)
    inv = _inv(db, device_id, create=True)
    inv.apps_command_id = cmd.id
    db.commit()
    await _event(user.id, device_id, "applications.discovery_started", {"command_id": cmd.id})
    return cmd


async def refresh_if_stale(db: Session, device_id: int) -> Optional[Command]:
    from app.database.models import Device

    if not AUTO_REFRESH:
        return None
    inv = _inv(db, device_id)
    has = (
        db.query(InstalledApplication)
        .filter(InstalledApplication.device_id == device_id, InstalledApplication.app_id.isnot(None))
        .first()
    )
    if has and inv and inv.apps_refreshed_at and datetime.utcnow() - inv.apps_refreshed_at < STALE_AFTER:
        return None
    dev = db.query(Device).filter(Device.id == device_id).first()
    user = db.query(User).filter(User.id == dev.user_id).first() if dev else None
    return await refresh(db, user, device_id, source="desktop") if user else None


def store_installed(db: Session, device_id: int, apps: list) -> int:
    db.query(InstalledApplication).filter(
        InstalledApplication.device_id == device_id
    ).delete()  # uninstalled apps go too
    now = datetime.utcnow()
    for a in apps[:2000]:
        if not isinstance(a, dict) or not a.get("app_id") or not a.get("name"):
            continue
        db.add(
            InstalledApplication(
                device_id=device_id,
                app_id=str(a["app_id"])[:32],
                name=str(a["name"])[:300],
                publisher=_s(a.get("publisher")),
                version=_s(a.get("version")),
                install_date=_s(a.get("install_date")),
                install_location=_s(a.get("install_location"), 1000),
                app_type=_s(a.get("type")),
                scope=_s(a.get("scope")),
                source=_s(a.get("source")),
                category=_s(a.get("category")),
                launchable=bool(a.get("launch")),
                discovered_at=now,
                details=json.dumps(
                    {
                        "capabilities": a.get("capabilities") or {},
                        "adapter": a.get("adapter"),
                        "limitations": (a.get("limitations") or [])[:5],
                        "duplicate_name": bool(a.get("duplicate_name")),
                        "launch_kind": (a.get("launch") or {}).get("kind"),
                    }
                ),
            )
        )
    return len(apps)


def _s(v, n: int = 300) -> Optional[str]:
    return str(v)[:n] if v not in (None, "") else None


async def _event(user_id: int, device_id: int, kind: str, payload: dict) -> None:
    try:
        await manager.broadcast_to_user(
            {
                "type": kind,
                "payload": {"device_id": device_id, **payload, "schema": 1, "at": datetime.utcnow().isoformat() + "Z"},
            },
            user_id,
        )
    except Exception:
        log.exception("app event failed")


async def on_result(db: Session, command: Command, status: str, output: str) -> bool:
    try:
        plan = json.loads(command.execution_plan or "{}")
    except ValueError:
        return False
    if plan.get("agent_type") != "app_op" or status not in ("completed", "failed", "cancelled", "denied"):
        return False
    try:
        data = json.loads(output or "{}")
    except ValueError:
        data = {"ok": False, "error": (output or "No answer from the PC.")[:300]}
    op, did = plan.get("op"), command.device_id
    inv = _inv(db, did, create=True)
    if op == "installed":
        if data.get("ok"):
            # keep the previous launch times across a refresh
            launched = {
                a.app_id: a.last_launched_at
                for a in db.query(InstalledApplication).filter(
                    InstalledApplication.device_id == did, InstalledApplication.last_launched_at.isnot(None)
                )
            }
            store_installed(db, did, data.get("applications") or [])
            for a in db.query(InstalledApplication).filter(
                InstalledApplication.device_id == did, InstalledApplication.app_id.in_(list(launched) or [""])
            ):
                a.last_launched_at = launched.get(a.app_id)
            inv.apps_status, inv.apps_error, inv.apps_refreshed_at = "ready", data.get("warning"), datetime.utcnow()
            db.commit()
            await _event(
                command.user_id,
                did,
                "applications.inventory_updated",
                {"count": data.get("count"), "command_id": command.id},
            )
        else:
            inv.apps_status = "failed"
            inv.apps_error = str(data.get("error") or ("The PC did not answer." if status == "failed" else status))[
                :500
            ]
            db.commit()
            await _event(
                command.user_id,
                did,
                "applications.discovery_failed",
                {"error": inv.apps_error, "command_id": command.id},
            )
    elif op == "running" and data.get("ok"):
        inv.running_json = json.dumps(data.get("running") or [])[:200000]
        inv.running_at = datetime.utcnow()
        db.commit()
        await _event(command.user_id, did, "applications.running_updated", {"command_id": command.id})
    elif op in ("launch", "open_with") and data.get("ok"):
        app_id = (data.get("app") or {}).get("app_id")
        row = (
            db.query(InstalledApplication)
            .filter(InstalledApplication.device_id == did, InstalledApplication.app_id == app_id)
            .first()
        )
        if row is not None and not data.get("already_running"):
            row.last_launched_at = datetime.utcnow()
            db.commit()
        await _event(
            command.user_id,
            did,
            "application.launch_completed" if data.get("verified") else "application.launch_unverified",
            {"app_id": app_id, "command_id": command.id},
        )
    elif op == "window" and data.get("ok"):
        await _event(
            command.user_id,
            did,
            "application.window_state_changed",
            {"window": data.get("window"), "command_id": command.id},
        )
    if command.conversation_id:
        from app.services import app_chat

        await app_chat.on_result(db, command, plan, status, data)
        return True
    return True  # no chat: the Applications screen reads the task result itself
