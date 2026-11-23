"""Audit trail for permission requests (permission_audit_events).

One row per significant step: created, routed, delivered, displayed, fallback, answered, expired, cancelled,
invalidated. It records who/where/when and the status change; it never records form values, file contents,
credentials or the full command text (the request summary is already a short plain-language description).
"""

from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import PermissionAuditEvent, PermissionRequest


def record(
    db: Session,
    req: PermissionRequest,
    event_type: str,
    *,
    from_status: Optional[str] = None,
    to_status: Optional[str] = None,
    device_id: Optional[int] = None,
    detail: str = "",
) -> PermissionAuditEvent:
    row = PermissionAuditEvent(
        permission_request_id=req.id,
        user_id=req.user_id,
        task_id=req.task_id or req.command_id,
        event_type=event_type[:60],
        from_status=from_status,
        to_status=to_status,
        device_id=device_id,
        detail=(detail or "")[:500] or None,
    )
    db.add(row)
    db.commit()
    return row


def trail(db: Session, request_id: int) -> list:
    rows = (
        db.query(PermissionAuditEvent)
        .filter(PermissionAuditEvent.permission_request_id == request_id)
        .order_by(PermissionAuditEvent.id)
        .all()
    )
    return [
        {
            "event": r.event_type,
            "from": r.from_status,
            "to": r.to_status,
            "device_id": r.device_id,
            "detail": r.detail,
            "at": r.created_at.isoformat() + "Z" if r.created_at else None,
        }
        for r in rows
    ]
