"""Builds what the planner is told about the conversation so far and the PC right now, so a follow-up
such as "open auth.py" or "run it" is understood from what just happened rather than from nothing.

Three layers go in, and only the useful part of each (a short transcript, not every message ever sent;
a summary of the desktop, not its whole state):
  1. the conversation  -> the last few messages and how the last task ended
  2. the task          -> the most recent task's outcome
  3. the desktop       -> active app, open apps, folder / file / site that were last used
"""

from sqlalchemy.orm import Session

from app.database.models import Message
from app.services import device_state_service

MAX_MESSAGES = 10
LINE_LIMIT = 220
TOTAL_LIMIT = 2200
OLDER_REQUESTS = 6


def _clip(text: str, limit: int = LINE_LIMIT) -> str:
    t = " ".join((text or "").split())
    return t if len(t) <= limit else t[: limit - 1] + "…"


def build_chat_context(db: Session, conversation_id: int, device_id: int) -> str:
    rows = (
        db.query(Message)
        .filter(Message.conversation_id == conversation_id, Message.message_type.in_(["text", "result"]))
        .order_by(Message.id.desc())
        .limit(MAX_MESSAGES)
        .all()
    )
    lines = []
    for m in reversed(rows):
        if m.role == "user":
            lines.append("User: " + _clip(m.content))
        elif m.message_type == "result":
            lines.append("Result: " + _clip(m.content))
        else:
            lines.append("NeuroDesk: " + _clip(m.content))

    parts = []
    if rows:  # a cheap summary of what came before the window: the older requests, one short line each (no model call)
        older = (
            db.query(Message)
            .filter(Message.conversation_id == conversation_id, Message.role == "user", Message.id < rows[-1].id)
            .order_by(Message.id.desc())
            .limit(OLDER_REQUESTS)
            .all()
        )
        if older:
            parts.append(
                "Earlier requests in this chat (oldest first): "
                + "; ".join(_clip(m.content, 70) for m in reversed(older))
            )
    if lines:
        parts.append("Conversation so far (oldest first):\n" + "\n".join(lines))
    state = device_state_service.format_state(device_state_service.get_state(db, device_id))
    if state:
        parts.append("The user's PC right now: " + state)
    if not parts:
        return ""
    parts.append(
        'Use the conversation and the PC state to understand words like "it", "that", "the project" or "the file". '
        "Do not repeat something the PC state shows is already done."
    )
    text = "\n".join(parts)
    return text if len(text) <= TOTAL_LIMIT else text[-TOTAL_LIMIT:]
