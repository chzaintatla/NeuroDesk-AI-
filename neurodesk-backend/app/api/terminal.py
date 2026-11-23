"""The command risk rules (app/security/command_risk.py) for the desktop Terminal screen, so commands typed there are
judged exactly like commands sent from the chat."""

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field

from app.api.deps import get_current_user
from app.database.models import User
from app.security import permission_service
from app.security.command_risk import analyze

router = APIRouter(prefix="/terminal", tags=["Terminal"])


class RiskIn(BaseModel):
    command: str = Field(..., max_length=4000)
    device_id: int | None = None


@router.post("/risk")
def risk(body: RiskIn, user: User = Depends(get_current_user)):
    r = analyze(body.command)
    return {"level": r.level, "reasons": r.reasons, "needs_admin": r.needs_admin, "confirm": r.confirm_in_chat}


@router.post("/audit")
def audit(body: RiskIn, user: User = Depends(get_current_user)):
    """A command run from the desktop Terminal screen, recorded in the audit log (the command text, not its output)."""
    from app.database.database import SessionLocal

    db = SessionLocal()
    try:
        r = analyze(body.command)
        permission_service.log_audit(
            db,
            user.id,
            "terminal_screen_command",
            result="allowed",
            device_id=body.device_id,
            detail=f"risk={r.level}; {body.command[:500]}",
        )
    finally:
        db.close()
    return {"ok": True}
