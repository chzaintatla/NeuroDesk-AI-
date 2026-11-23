"""Gmail accounts open in the user's browser profiles (reported by the NeuroDesk extension), and which one each
chat uses.

BrowserSessionDiscoveryService: `upsert_discovered` turns the PC's report (profiles, their open Gmail tabs, the
address Gmail shows if it shows one) into rows with NeuroDesk's own ids. A row is "available" only while that
profile is connected and that Gmail tab is open; anything not reported now becomes "unavailable".

EmailAccountSelectionService: `select` / `selected` / `clear` keep the choice on the conversation, so follow-ups
("reply to the second one") use the same account until the user switches. Nothing here ever holds cookies,
tokens or browser storage; there are none to hold.
"""

import re
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import BrowserEmailSession, Conversation

_OPTION_ID = re.compile(r"#(\d+)\b")


def label(s: BrowserEmailSession) -> str:
    who = s.email if (s.verified and s.email) else f"Gmail account {s.account_index} (address not shown — unverified)"
    return f"#{s.id} · {s.browser} · {s.profile_label or 'unnamed profile'} · {who}"


def out(s: BrowserEmailSession) -> dict:
    return {
        "id": s.id,
        "device_id": s.device_id,
        "browser": s.browser,
        "profile_label": s.profile_label,
        "account_index": s.account_index,
        "email": s.email if s.verified else None,
        "verified": bool(s.verified),
        "tab_title": None,
        "status": s.status,
        "last_error": s.last_error,
        "last_seen_at": s.last_seen_at.isoformat() + "Z" if s.last_seen_at else None,
        "label": label(s),
    }


def upsert_discovered(db: Session, user_id: int, device_id: int, profiles: list) -> list:
    now = datetime.utcnow()
    seen = set()
    for p in profiles or []:
        install_id = str(p.get("install_id") or "")[:64]
        if not install_id:
            continue
        for a in (p.get("accounts") or []) if p.get("connected") else []:
            index = int(a.get("account_index") or 0)
            row = (
                db.query(BrowserEmailSession)
                .filter(
                    BrowserEmailSession.user_id == user_id,
                    BrowserEmailSession.device_id == device_id,
                    BrowserEmailSession.install_id == install_id,
                    BrowserEmailSession.account_index == index,
                )
                .first()
            )
            if row is None:
                row = BrowserEmailSession(
                    user_id=user_id, device_id=device_id, install_id=install_id, account_index=index
                )
                db.add(row)
            email = (a.get("email") or "").strip().lower() or None
            verified = bool(a.get("verified")) and bool(email)
            if row.verified and row.email and verified and email != row.email:
                # another Google account now sits at this index: the old choice must not carry over to it
                row.status = "unavailable"
                row.last_error = f"{row.email} is no longer open at this position; {email} is."
                db.flush()
                row = BrowserEmailSession(
                    user_id=user_id, device_id=device_id, install_id=install_id, account_index=index
                )
                db.add(row)
            row.browser = str(p.get("browser") or "Browser")[:40]
            row.profile_label = str(p.get("profile_label") or "")[:60]
            row.email = email if verified else None
            row.verified = 1 if verified else 0
            row.status = "available"
            row.last_error = None
            row.last_seen_at = now
            db.flush()
            seen.add(row.id)
    for row in db.query(BrowserEmailSession).filter(
        BrowserEmailSession.user_id == user_id, BrowserEmailSession.device_id == device_id
    ):
        if row.id not in seen and row.status == "available":
            row.status = "unavailable"
            row.last_error = (
                "Not open now: the profile is closed, its extension is not connected, or the Gmail tab was closed."
            )
    db.commit()
    return (
        db.query(BrowserEmailSession)
        .filter(
            BrowserEmailSession.user_id == user_id,
            BrowserEmailSession.device_id == device_id,
            BrowserEmailSession.status == "available",
        )
        .order_by(BrowserEmailSession.id)
        .all()
    )


def sessions_for(db: Session, user_id: int, available_only: bool = False) -> list:
    q = db.query(BrowserEmailSession).filter(BrowserEmailSession.user_id == user_id)
    if available_only:
        q = q.filter(BrowserEmailSession.status == "available")
    return q.order_by(BrowserEmailSession.id).all()


def get(db: Session, user_id: int, session_id: Optional[int]) -> Optional[BrowserEmailSession]:
    if not session_id:
        return None
    return (
        db.query(BrowserEmailSession)
        .filter(BrowserEmailSession.id == session_id, BrowserEmailSession.user_id == user_id)
        .first()
    )


def selected(db: Session, conv: Conversation) -> Optional[BrowserEmailSession]:
    return get(db, conv.user_id, conv.email_session_id)


def select(db: Session, conv: Conversation, session: BrowserEmailSession) -> None:
    conv.email_session_id = session.id
    db.commit()


def clear(db: Session, conv: Conversation) -> None:
    conv.email_session_id = None
    db.commit()


def mark_unavailable(db: Session, session: BrowserEmailSession, why: str) -> None:
    session.status = "unavailable"
    session.last_error = why[:500]
    db.commit()


def option_id(text: str) -> Optional[int]:
    m = _OPTION_ID.search(text or "")
    return int(m.group(1)) if m else None
