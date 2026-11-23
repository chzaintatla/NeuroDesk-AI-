"""What the understanding layer knows and kept, for the signed-in user: the capabilities it documents (from the Tool
Registry), their own interpretation history, and a way to delete that history. Nothing here runs anything."""

import json

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.models import ClarificationState, CommandInterpretation, User
from app.understanding import capabilities, learning

router = APIRouter(prefix="/understanding", tags=["Understanding"])


@router.get("/capabilities")
def list_capabilities(user: User = Depends(get_current_user)):
    recs = capabilities.all_records()
    return {
        "version": capabilities.registry_version(),
        "count": len(recs),
        "capabilities": [r.model_dump() for r in recs],
    }


@router.get("/history")
def my_history(limit: int = 30, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    rows = (
        db.query(CommandInterpretation)
        .filter(CommandInterpretation.user_id == user.id)
        .order_by(CommandInterpretation.id.desc())
        .limit(max(1, min(limit, 100)))
        .all()
    )
    return [
        {
            "id": r.id,
            "conversation_id": r.conversation_id,
            "command_id": r.command_id,
            "message": r.original_message,
            "understood_as": r.normalized_message,
            "intent": r.intent,
            "feasibility": r.feasibility,
            "outcome": r.outcome,
            "created_at": r.created_at.isoformat() + "Z" if r.created_at else None,
        }
        for r in rows
    ]


@router.get("/pending")
def my_open_questions(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    rows = (
        db.query(ClarificationState)
        .filter(ClarificationState.user_id == user.id, ClarificationState.status == "pending")
        .all()
    )
    return [
        {
            "id": r.id,
            "conversation_id": r.conversation_id,
            "question": r.pending_question,
            "missing": json.loads(r.missing_fields or "[]"),
        }
        for r in rows
    ]


@router.delete("/history")
def delete_my_history(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    return learning.delete_user_data(db, user.id)
