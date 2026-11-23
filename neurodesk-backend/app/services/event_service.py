"""The step-by-step history of a task (created, approved, sent to the PC, running, finished).

Each event is saved and, when something is listening, pushed to the apps as `execution.event` so the
progress screen shows what really happened instead of a guess.
"""

import json
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, ExecutionEvent
from app.websocket.manager import manager
from app.websocket.protocol import build_message


def event_out(e: ExecutionEvent) -> dict:
    try:
        meta = json.loads(e.meta) if e.meta else {}
    except Exception:
        meta = {}
    return {
        "id": e.id,
        "command_id": e.command_id,
        "event_type": e.event_type,
        "message": e.message,
        "meta": meta,
        "created_at": e.created_at.isoformat() + "Z" if e.created_at else None,
    }


def record_event(
    db: Session, command: Command, event_type: str, message: str, meta: Optional[dict] = None
) -> ExecutionEvent:
    last = (
        db.query(ExecutionEvent)
        .filter(ExecutionEvent.command_id == command.id)
        .order_by(ExecutionEvent.id.desc())
        .first()
    )
    if last and last.event_type == event_type and last.message == message:
        return last  # the agent can report the same status twice
    row = ExecutionEvent(
        command_id=command.id,
        device_id=command.device_id,
        event_type=event_type,
        message=message,
        meta=json.dumps(meta) if meta else None,
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


async def emit_event(
    db: Session, command: Command, event_type: str, message: str, meta: Optional[dict] = None
) -> ExecutionEvent:
    row = record_event(db, command, event_type, message, meta)
    await manager.send_to_device(
        build_message(
            "execution.event", {**event_out(row), "conversation_id": command.conversation_id}, task_id=str(command.id)
        ),
        command.device_id,
    )
    return row


def events_for(db: Session, command_id: int) -> list:
    rows = (
        db.query(ExecutionEvent).filter(ExecutionEvent.command_id == command_id).order_by(ExecutionEvent.id.asc()).all()
    )
    return [event_out(r) for r in rows]
