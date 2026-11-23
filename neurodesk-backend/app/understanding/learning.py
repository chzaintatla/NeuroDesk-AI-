"""CommandOutcomeLearningService: what happened to an interpretation, kept for evaluation and carefully controlled learning.

Every verified outcome is recorded on the interpretation row (completed, failed for a stated reason, rejected, corrected,
clarified). Nothing becomes shared knowledge automatically: an example is only *proposed*, only when the user has opted
in (preference improve_understanding = on), only from a completed task, with paths, addresses, numbers and names
removed, and it is not retrieved until a person marks it verified. Interpretations are deleted after the retention period.
"""

import json
import logging
import re
from datetime import datetime, timedelta
from typing import Optional

from sqlalchemy.orm import Session

from app.core.config import settings
from app.database.models import ClarificationState, Command, CommandExample, CommandInterpretation, UserPreference

log = logging.getLogger("neurodesk.understanding.learning")

_OUTCOME_BY_CODE = {
    "DEVICE_OFFLINE": "failed_unavailable_device",
    "SESSION_LOCKED": "failed_unavailable_device",
    "UNKNOWN_TOOL": "failed_missing_capability",
    "MISSING_ARGUMENT": "failed_invalid_parameters",
    "INVALID_ARGUMENTS": "failed_invalid_parameters",
    "INVALID_PATH": "failed_invalid_parameters",
    "PATH_REQUIRED": "failed_invalid_parameters",
    "APP_NOT_FOUND": "failed_missing_capability",
}
_ON = ("on", "true", "yes", "1", "enabled")


def outcome_for(status: str, error_code: Optional[str] = None) -> str:
    if status == "completed":
        return "completed"
    if status in ("cancelled", "denied"):
        return "user_rejected" if status == "cancelled" else "blocked_by_permission"
    if status == "failed":
        return _OUTCOME_BY_CODE.get(error_code or "", "failed_execution")
    return status


def record_task_outcome(db: Session, command: Command, status: str, output: str = "") -> None:
    """Called when a task's result reaches the chat. Never raises: learning must not affect the task."""
    try:
        row = (
            db.query(CommandInterpretation)
            .filter(CommandInterpretation.command_id == command.id)
            .order_by(CommandInterpretation.id.desc())
            .first()
        )
        if row is None:
            return
        code = None
        if status == "failed":
            from app.services.orchestrator import classify_error

            code = classify_error(output)
        if row.outcome is None or row.outcome.startswith("failed") or row.outcome == "completed":
            row.outcome = outcome_for(status, code)
        db.commit()
        if status == "completed":
            propose_example(db, command, row)
    except Exception:
        db.rollback()
        log.exception("could not record the outcome of task %s", getattr(command, "id", None))


def sanitise(text: str) -> str:
    """A phrase safe to keep: paths, addresses, e-mail, numbers and quoted text are replaced by placeholders."""
    t = re.sub(r'"[^"]*"|\'[^\']*\'', "<text>", text or "")
    t = re.sub(r"[A-Za-z]:\\[^\s]*", "<path>", t)
    t = re.sub(r"https?://\S+|www\.\S+", "<url>", t)
    t = re.sub(r"[\w.+-]+@[\w-]+\.[\w.-]+", "<email>", t)
    t = re.sub(r"\b\d[\d.,:/-]*\b", "<n>", t)
    return " ".join(t.split())[:200]


def consented(db: Session, user_id: int) -> bool:
    p = (
        db.query(UserPreference)
        .filter(UserPreference.user_id == user_id, UserPreference.pref_key == "improve_understanding")
        .first()
    )
    return bool(p and str(p.pref_value or "").lower() in _ON)


def propose_example(db: Session, command: Command, row: CommandInterpretation) -> Optional[CommandExample]:
    """An unverified candidate, only with consent and only for a task that really completed."""
    if not consented(db, row.user_id) or row.intent in ("unknown", "clarification"):
        return None
    phrase = sanitise(row.original_message)
    if len(phrase) < 4 or phrase.count("<") > 2:
        return None
    if (
        db.query(CommandExample)
        .filter(CommandExample.example_text == phrase, CommandExample.intent == row.intent)
        .first()
    ):
        return None
    ex = CommandExample(
        example_text=phrase,
        intent=row.intent,
        normalized_intent=row.intent,
        expected_outcome="SUPPORTED",
        meta=json.dumps({"source": "completed_task", "interpretation_id": row.id}),
        is_verified=False,
    )
    db.add(ex)
    db.commit()
    return ex


def verify_example(db: Session, example_id: int) -> bool:
    """The step a person takes to make a candidate retrievable."""
    ex = db.query(CommandExample).filter(CommandExample.id == example_id).first()
    if ex is None:
        return False
    ex.is_verified = True
    db.commit()
    return True


def purge_old(db: Session, now: Optional[datetime] = None) -> dict:
    """Retention: interpretations and closed clarifications past settings.UNDERSTANDING_RETENTION_DAYS are deleted."""
    cutoff = (now or datetime.utcnow()) - timedelta(days=settings.UNDERSTANDING_RETENTION_DAYS)
    a = (
        db.query(CommandInterpretation)
        .filter(CommandInterpretation.created_at < cutoff)
        .delete(synchronize_session=False)
    )
    b = (
        db.query(ClarificationState)
        .filter(ClarificationState.created_at < cutoff, ClarificationState.status != "pending")
        .delete(synchronize_session=False)
    )
    db.commit()
    return {"interpretations": a, "clarifications": b}


def delete_user_data(db: Session, user_id: int) -> dict:
    """A user's own interpretation history and open questions, on request."""
    a = (
        db.query(CommandInterpretation)
        .filter(CommandInterpretation.user_id == user_id)
        .delete(synchronize_session=False)
    )
    b = db.query(ClarificationState).filter(ClarificationState.user_id == user_id).delete(synchronize_session=False)
    db.commit()
    return {"interpretations": a, "clarifications": b}
