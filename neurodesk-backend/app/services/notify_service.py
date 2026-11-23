"""One place that records a notification for the user and pushes it live to their phone.

The row is what the Notifications screen lists (and what the phone fetches after being closed);
the `notification.new` message lets a connected phone show it immediately.
"""

from datetime import datetime

from sqlalchemy.orm import Session

from app.database.models import Notification, Device
from app.websocket.manager import manager
from app.websocket.protocol import build_message


async def notify(
    db: Session,
    user_id: int,
    title: str,
    message: str,
    kind: str = "system",
    device_id: int | None = None,
    command_id: int | None = None,
) -> Notification:
    row = Notification(
        user_id=user_id,
        title=title[:80],
        message=message[:500],
        kind=kind,
        command_id=command_id,
        is_read=0,
        created_at=datetime.utcnow(),
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    ids = [device_id] if device_id else [d.id for d in db.query(Device).filter(Device.user_id == user_id).all()]
    msg = build_message(
        "notification.new",
        {"id": row.id, "title": row.title, "message": row.message, "kind": kind, "command_id": command_id},
    )
    for did in ids:
        await manager.send_to_kind(msg, did, "mobile")
    return row
