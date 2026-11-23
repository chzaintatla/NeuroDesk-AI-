"""Email accounts: the Gmail accounts open in the user's browser profiles (no Google Cloud setup needed), which one
a chat uses, reply-sending policies, and the optional Google sign-in (OAuth) connection.

Responses carry only what is safe to show on a phone: browser, profile name, Gmail account position, and the
address only when Gmail itself showed it. Never cookies, tokens or browser storage (the server has none).
"""

from datetime import datetime, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.core.security import create_access_token, decode_access_token
from app.database.models import Device, EmailAccount, EmailSendPolicy, User
from app.services import browser_mail, conversation_service, gmail_service

router = APIRouter(tags=["email"])


# ---------------------------------------------------------------- browser sessions


@router.get("/email/browser-sessions")
def list_sessions(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return [browser_mail.out(s) for s in browser_mail.sessions_for(db, user.id)]


class DiscoverIn(BaseModel):
    device_id: int


@router.post("/email/browser-sessions/discover")
async def discover(body: DiscoverIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Asks that PC which profiles are connected and which Gmail accounts are open. The answer arrives as a task
    result (and updates GET /email/browser-sessions)."""
    from app.services.dispatch_service import create_and_dispatch

    device = db.query(Device).filter(Device.id == body.device_id, Device.user_id == user.id).first()
    if device is None:
        raise HTTPException(status_code=404, detail="Device not found")
    plan = {
        "agent_type": "browser_mail",
        "tool": "email",
        "action": "list",
        "op": "discover",
        "install_id": None,
        "args": {},
        "purpose": {"kind": "discover", "next": None},
        "target": "Find the Gmail accounts open in your browsers",
    }
    command = await create_and_dispatch(
        db, user, device.id, "Find the Gmail accounts open in your browsers", plan, "mobile"
    )
    return {"command_id": command.id, "status": command.status}


class ConversationAccountIn(BaseModel):
    session_id: Optional[int] = None  # null: no account chosen (the next email request asks)


@router.put("/conversations/{conversation_id}/email-session")
def choose_for_conversation(
    conversation_id: int,
    body: ConversationAccountIn,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    conv = conversation_service.get_owned(db, user.id, conversation_id)
    if conv is None:
        raise HTTPException(status_code=404, detail="Conversation not found")
    if body.session_id is None:
        browser_mail.clear(db, conv)
        return {"session": None}
    session = browser_mail.get(db, user.id, body.session_id)
    if session is None:
        raise HTTPException(status_code=404, detail="Email account not found")
    browser_mail.select(db, conv, session)
    return {"session": browser_mail.out(session)}


# ---------------------------------------------------------------- sending policy


class PolicyIn(BaseModel):
    session_id: Optional[int] = None
    account_id: Optional[int] = None
    mode: str = Field("confirm", pattern="^(confirm|auto)$")
    allowed_recipients: str = Field("", max_length=2000)  # comma-separated addresses or @domains
    max_per_day: int = Field(10, ge=1, le=50)
    expires_in_hours: int = Field(24, ge=1, le=24 * 30)


def _policy_out(p: Optional[EmailSendPolicy]) -> dict:
    if p is None:
        return {"mode": "confirm", "allowed_recipients": "", "max_per_day": 10, "expires_at": None}
    return {
        "mode": p.mode,
        "allowed_recipients": p.allowed_recipients,
        "max_per_day": p.max_per_day,
        "expires_at": p.expires_at.isoformat() + "Z" if p.expires_at else None,
    }


@router.get("/email/policy")
def get_policy(
    session_id: Optional[int] = None,
    account_id: Optional[int] = None,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    from app.services.email_agent import policy_for

    return _policy_out(policy_for(db, user.id, account_id, session_id))


@router.put("/email/policy")
def put_policy(body: PolicyIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Policy A ("confirm", the default): every reply is shown and sent only when the user says so.
    Policy B ("auto"): replies to the listed recipients only, up to max_per_day, until it expires."""
    from app.services.email_agent import policy_for

    if bool(body.session_id) == bool(body.account_id):
        raise HTTPException(status_code=400, detail="Give either session_id or account_id.")
    if body.session_id and browser_mail.get(db, user.id, body.session_id) is None:
        raise HTTPException(status_code=404, detail="Email account not found")
    if (
        body.account_id
        and db.query(EmailAccount).filter(EmailAccount.id == body.account_id, EmailAccount.user_id == user.id).first()
        is None
    ):
        raise HTTPException(status_code=404, detail="Email account not found")
    rules = ",".join(r.strip().lower() for r in body.allowed_recipients.split(",") if r.strip())
    if body.mode == "auto" and not rules:
        raise HTTPException(
            status_code=400, detail="Automatic sending needs at least one allowed recipient or @domain."
        )
    p = policy_for(db, user.id, body.account_id, body.session_id)
    if p is None:
        p = EmailSendPolicy(user_id=user.id, account_id=body.account_id, browser_session_id=body.session_id)
        db.add(p)
    p.mode = body.mode
    p.allowed_recipients = rules
    p.max_per_day = body.max_per_day
    p.expires_at = datetime.utcnow() + timedelta(hours=body.expires_in_hours) if body.mode == "auto" else None
    db.commit()
    return _policy_out(p)


# ---------------------------------------------------------------- Google sign-in (optional)


@router.get("/gmail/status")
def gmail_status(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    accounts = db.query(EmailAccount).filter(EmailAccount.user_id == user.id).all()
    return {
        "configured": gmail_service.configured(),
        "accounts": [
            {"id": a.id, "email": a.email, "connected_at": a.connected_at.isoformat() + "Z" if a.connected_at else None}
            for a in accounts
        ],
    }


@router.get("/gmail/connect")
def gmail_connect(user: User = Depends(get_current_user)):
    if not gmail_service.configured():
        raise HTTPException(
            status_code=503, detail="Google sign-in is not set up on this server. Use the browser extension instead."
        )
    state = create_access_token({"gmail_state": user.id}, timedelta(minutes=10))  # no "sub": useless as a login token
    return {"auth_url": gmail_service.auth_url(state)}


@router.get("/gmail/oauth/callback", response_class=HTMLResponse)
def gmail_callback(code: str = "", state: str = "", error: str = "", db: Session = Depends(get_db)):
    payload = decode_access_token(state) or {}
    user_id = payload.get("gmail_state")
    if error or not code or not user_id:
        return HTMLResponse(
            "<h3>Gmail was not connected.</h3><p>You can close this page and try again from NeuroDesk.</p>",
            status_code=400,
        )
    try:
        account = gmail_service.save_account(db, int(user_id), gmail_service.exchange_code(code))
    except gmail_service.GmailError as exc:
        return HTMLResponse(f"<h3>Gmail was not connected.</h3><p>{exc.message}</p>", status_code=400)
    return HTMLResponse(
        f"<h3>Connected {account.email} to NeuroDesk.</h3><p>You can close this page and go back to the app.</p>"
    )


@router.delete("/gmail/accounts/{account_id}")
def gmail_disconnect(account_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    account = db.query(EmailAccount).filter(EmailAccount.id == account_id, EmailAccount.user_id == user.id).first()
    if account is None:
        raise HTTPException(status_code=404, detail="Account not found")
    gmail_service.revoke(db, account)
    return {"message": "Disconnected"}
