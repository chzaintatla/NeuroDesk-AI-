"""Housekeeping that runs every minute in the background:
- approval questions nobody answered in time expire, and their task is cancelled (never run later by surprise);
- tasks stuck "running" far longer than any real task are marked failed, so they don't look busy forever."""
import asyncio
import logging
from datetime import datetime, timedelta

from app.database.db import SessionLocal
from app.database.models import Command, PermissionRequest
from app.services.dispatch_service import finish_in_conversation
from app.services.event_service import emit_event
from app.services import permission_audit, permission_events

log = logging.getLogger("neurodesk.sweeper")

TICK_SECONDS = 60
TASK_TIMEOUT = timedelta(hours=2)  # installs and long downloads can take a while; nothing real takes this long


async def expire_requests(db, now: datetime) -> list:
    stale = (db.query(PermissionRequest)
             .filter(PermissionRequest.status == "pending", PermissionRequest.expires_at.isnot(None), PermissionRequest.expires_at < now)
             .all())
    for req in stale:
        req.status = "expired"
        req.resolved_at = now
        db.commit()
        permission_audit.record(db, req, "expired", from_status="pending", to_status="expired", detail="nobody answered in time")
        await permission_events.publish(req, "expired")
        command = db.query(Command).filter(Command.id == req.command_id).first()
        if command is not None and req.category == "external":
            # an app's own prompt (Claude Code): the app sees "expired" and goes on without that action
            if command.status == "awaiting_permission":
                command.status = "running"
            db.commit()
            continue
        if command is not None and command.status == "awaiting_permission":
            command.status = "cancelled"
        db.commit()
        if command is not None and command.status == "cancelled":
            await emit_event(db, command, "permission_expired", "Nobody answered the approval request in time, so it was not run")
            await finish_in_conversation(db, command, "cancelled", "The approval request expired, so this was not run.")
    return [r.id for r in stale]


async def time_out_tasks(db, now: datetime) -> list:
    stuck = db.query(Command).filter(Command.status == "running", Command.created_at < now - TASK_TIMEOUT).all()
    for command in stuck:
        command.status = "failed"
        db.commit()
        await emit_event(db, command, "timed_out", "No result from the PC after 2 hours")
        await finish_in_conversation(db, command, "failed", "Timed out: the PC never reported a result.")
    return [c.id for c in stuck]


async def sweep_once() -> None:
    db = SessionLocal()
    try:
        now = datetime.utcnow()
        await expire_requests(db, now)
        await time_out_tasks(db, now)
        from app.api.files import purge_old  # here: files is an API module
        purge_old(db=db)
    finally:
        db.close()


async def sweeper_loop() -> None:
    while True:
        try:
            await sweep_once()
        except Exception:
            log.exception("sweep failed")
        await asyncio.sleep(TICK_SECONDS)
