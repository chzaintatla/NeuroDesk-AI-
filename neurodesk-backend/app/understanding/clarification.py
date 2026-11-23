"""CommandClarificationService: a focused question, remembered in the database, answered later.

A question is a Command in status "clarification_needed" (so the chat history, the phone's buttons and the WebSocket
`clarification` event all work as they already do) plus a ClarificationState row that holds how the answer completes
the request. It survives reconnects and app restarts, expires, and belongs to one user. An answer never grants
permission: it only completes the request, which then goes through the normal handlers and the Permission Engine.
"""

import json
import logging
import re
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import List, Optional

from sqlalchemy.orm import Session

from app.core.config import settings
from app.database.models import ClarificationState, Command, User
from app.services import conversation_service
from app.services.event_service import emit_event
from app.websocket.protocol import build_message

log = logging.getLogger("neurodesk.understanding.clarification")

YES = re.compile(
    r"^\s*(?:yes|yeah|yep|yup|y|sure|ok|okay|confirm(?:ed)?|go\s+ahead|do\s+it|correct|right|exactly|that(?:'s|\s+is)\s+(?:right|correct)|yes\s+please|please\s+do)\b[\s.!]*(?:please)?[\s.!]*$",
    re.I,
)
NO = re.compile(
    r"^\s*(?:no|nope|nah|cancel|stop|never\s*mind|don'?t|do\s+not|not\s+that|forget\s+it|abort)\b[\s.!]*$", re.I
)
_ORDINAL = {
    "first": 0,
    "1": 0,
    "one": 0,
    "second": 1,
    "2": 1,
    "two": 1,
    "third": 2,
    "3": 2,
    "three": 2,
    "fourth": 3,
    "4": 3,
}


@dataclass
class Answer:
    kind: str  # resolved | cancelled | not_an_answer
    text: Optional[str] = None  # the completed request, for the normal handlers
    chose: Optional[str] = None


def pending(db: Session, user_id: int, conversation_id: Optional[int]) -> Optional[ClarificationState]:
    """The newest open question of this user in this conversation; stale ones are closed on the way."""
    if not conversation_id:
        return None
    now = datetime.utcnow()
    row = None
    for r in (
        db.query(ClarificationState)
        .filter(
            ClarificationState.user_id == user_id,
            ClarificationState.conversation_id == conversation_id,
            ClarificationState.status == "pending",
        )
        .order_by(ClarificationState.id.desc())
        .all()
    ):
        if r.expires_at and r.expires_at < now:
            r.status = "expired"
            _close_command(db, r.task_id, "cancelled")
        elif row is None:
            row = r
        else:
            r.status = "superseded"
    db.commit()
    return row


def _close_command(db: Session, task_id: Optional[int], status: str) -> None:
    if not task_id:
        return
    c = db.query(Command).filter(Command.id == task_id, Command.status == "clarification_needed").first()
    if c:
        c.status = status


def _quote(v: str) -> str:
    v = v.strip().strip("\"'")
    return f'"{v}"' if " " in v else v


def interpret(state: ClarificationState, text: str) -> Answer:
    partial = json.loads(state.partial_intent or "{}")
    options = partial.get("options") or []
    t = text.strip()
    low = t.lower()

    if NO.match(t):
        return Answer("cancelled")
    for o in options:  # a tapped button sends its label back
        if low == o["label"].lower().rstrip(".!") or (len(low) > 2 and low in o["label"].lower() and not YES.match(t)):
            return Answer("cancelled") if not o.get("text") else Answer("resolved", o["text"], o["label"])
    if options:
        word = re.sub(r"[^a-z0-9 ]", "", low).split()
        for w in word:
            if w in _ORDINAL and _ORDINAL[w] < len(options) and len(word) <= 3:
                o = options[_ORDINAL[w]]
                return Answer("cancelled") if not o.get("text") else Answer("resolved", o["text"], o["label"])
    if partial.get("kind") == "confirm":
        if YES.match(t):
            return Answer("resolved", partial.get("confirmed_text"), "yes")
        return Answer("not_an_answer")
    if partial.get("kind") == "slot" and partial.get("template"):
        if options and not any(o["label"].lower() in low or low in o["label"].lower() for o in options):
            return Answer("not_an_answer")
        if "?" in t or len(t) > 200 or YES.match(t):
            return Answer("not_an_answer")
        value = re.sub(r"^(?:it(?:'s|\s+is)|the|use|i\s+mean|that\s+one|called)\s+", "", t, flags=re.I)
        filled = partial["template"].replace("{app}", value).replace("{file}", _quote(value))
        return Answer("resolved", filled, value)
    return Answer("not_an_answer")


async def ask(
    db: Session,
    user: User,
    device_id: Optional[int],
    conv,
    original_text: str,
    question: str,
    options: List[dict],
    missing: List[str],
    partial: dict,
) -> Command:
    """Records and sends the question. `options` are [{"label", "text"}]: `text` is the request that choice means (None = stop)."""
    labels = [o["label"] for o in options]
    cmd = Command(
        user_id=user.id,
        device_id=device_id,
        command=original_text[:2000],
        status="clarification_needed",
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps({"type": "understanding_clarification", "intent": "clarify", "options": labels}),
    )
    db.add(cmd)
    db.commit()
    db.refresh(cmd)
    state = ClarificationState(
        user_id=user.id,
        conversation_id=conv.id if conv else None,
        task_id=cmd.id,
        pending_question=question[:500],
        missing_fields=json.dumps(missing),
        partial_intent=json.dumps({**partial, "options": options, "original": original_text[:500]}),
        status="pending",
        expires_at=datetime.utcnow() + timedelta(minutes=settings.UNDERSTANDING_CLARIFY_TTL_MINUTES),
    )
    db.add(state)
    db.commit()
    if conv:
        msg = conversation_service.add_message(
            db, conv, "assistant", question, "text", cmd.id, {"options": labels, "clarification": True}
        )
        await conversation_service.push_message(db, user.id, msg, cmd.status)
    await emit_event(db, cmd, "waiting_clarification", question[:200])
    from app.services import orchestrator

    await orchestrator._to_user(
        db,
        user.id,
        device_id,
        build_message(
            "clarification",
            {"command_id": cmd.id, "intent": "understanding.clarify", "question": question, "options": labels},
            task_id=str(cmd.id),
        ),
    )
    return cmd


def close(db: Session, state: ClarificationState, status: str) -> None:
    state.status = status
    _close_command(db, state.task_id, "cancelled" if status != "resolved" else "completed")
    db.commit()
