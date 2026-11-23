"""Email composer API: one workflow for new mail, replies and forwards.

POST /email/drafts            create a draft from a connected account (From is that account's address; any "from" you send is ignored)
PATCH /email/drafts/{id}      edit To/Cc/Bcc/subject/body/attachments (a new version every time)
POST /email/drafts/{id}/send  send exactly the version you reviewed: {"version": N, "approve": true}
POST /email/messages/{id}/reply | /forward   start a reply / forward draft (the recipient is shown in the draft for review)
GET  /email/send-records      what was sent, with the provider's message id and whether Gmail's Sent folder confirmed it

Errors: {"detail": {"code", "message", "recoverable", "retry_safe"}}. Never a token or a stack trace.
"""

from typing import List, Optional, Union

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.models import EmailDraft, EmailLog, EmailSendRecord, User
from app.schemas.master_schemas import EmailSend
from app.services import email_composer as ec, gmail_service

router = APIRouter(prefix="/email", tags=["Email"])


def _err(exc: ec.ComposeError) -> HTTPException:
    return HTTPException(
        status_code=exc.status,
        detail={"code": exc.code, "message": exc.message, "recoverable": exc.recoverable, "retry_safe": exc.retry_safe},
    )


class DraftIn(BaseModel):
    email_account_id: int
    to: Union[List[str], str] = Field(default_factory=list)
    cc: Union[List[str], str] = Field(default_factory=list)
    bcc: Union[List[str], str] = Field(default_factory=list)
    subject: str = ""
    body: str = ""
    attachment_ids: List[str] = Field(default_factory=list)
    conversation_id: Optional[int] = None


class DraftPatch(BaseModel):
    email_account_id: Optional[int] = None
    to: Optional[Union[List[str], str]] = None
    cc: Optional[Union[List[str], str]] = None
    bcc: Optional[Union[List[str], str]] = None
    subject: Optional[str] = None
    body: Optional[str] = None
    attachment_ids: Optional[List[str]] = None


class SendIn(BaseModel):
    version: int
    approve: bool = False


@router.post("/drafts")
def create_draft(body: DraftIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        d = ec.create_draft(
            db,
            user,
            body.email_account_id,
            body.to,
            body.cc,
            body.bcc,
            body.subject,
            body.body,
            body.attachment_ids,
            body.conversation_id,
        )
    except ec.ComposeError as exc:
        raise _err(exc)
    return ec.out(d)


@router.get("/drafts")
def list_drafts(
    conversation_id: Optional[int] = None, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    q = db.query(EmailDraft).filter(
        EmailDraft.user_id == user.id, EmailDraft.draft_status.in_(("draft", "failed", "unknown"))
    )
    if conversation_id:
        q = q.filter(EmailDraft.conversation_id == conversation_id)
    return [ec.out(d) for d in q.order_by(EmailDraft.id.desc()).limit(50)]


@router.get("/drafts/{draft_id}")
def get_draft(draft_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return ec.out(ec.get_draft(db, user, draft_id))
    except ec.ComposeError as exc:
        raise _err(exc)


@router.patch("/drafts/{draft_id}")
def patch_draft(draft_id: int, body: DraftPatch, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return ec.out(ec.update_draft(db, user, draft_id, body.model_dump(exclude_unset=True)))
    except ec.ComposeError as exc:
        raise _err(exc)


@router.post("/drafts/{draft_id}/cancel")
def cancel_draft(draft_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return ec.out(ec.cancel_draft(db, user, draft_id))
    except ec.ComposeError as exc:
        raise _err(exc)


@router.post("/drafts/{draft_id}/send")
def send_draft(draft_id: int, body: SendIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        res = ec.send_draft(db, user, draft_id, body.version, body.approve)
    except ec.ComposeError as exc:
        raise _err(exc)
    rec = ec.record_out(res["record"])
    return {
        "draft": ec.out(res["draft"]),
        "record": rec,
        "duplicate": res["duplicate"],
        "message": (
            "Sent, and Gmail's Sent folder confirms it."
            if rec["verified"]
            else "Gmail accepted the email, but I could not confirm it in Sent yet."
        ),
    }


def _summary(m: dict) -> dict:
    """What a list row needs; never the body."""
    return {
        "id": m["id"],
        "thread_id": m["thread_id"],
        "from": m["from"],
        "from_address": m["from_address"],
        "to": m["to"],
        "subject": m["subject"],
        "snippet": m["snippet"],
        "received_at": m["received_at"],
        "unread": m["unread"],
        "important": m["important"],
        "labels": m["labels"],
        "attachment_names": [a["name"] for a in m["attachments"]],
        "link": m["link"],
    }


@router.get("/accounts/{account_id}/messages")
async def list_messages(
    account_id: int,
    q: str = Query("", max_length=200),
    label: str = Query("", max_length=60),
    limit: int = Query(20, ge=1, le=50),
    page_token: Optional[str] = Query(None, max_length=200),
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Inbox / one label / a Gmail search (same syntax as Gmail's search box) for the account you pick. Newest first, paged."""
    import asyncio

    try:
        a = ec.account_for(db, user, account_id)
        why = None if a.refresh_token_enc else f"{a.email} needs to be connected again."
        if why:
            raise ec.ComposeError("EMAIL_ACCOUNT_UNAUTHORIZED", why, 401, recoverable=False)
        ids = [label] if label else (["INBOX"] if not q else [])
        msgs, nxt = await asyncio.get_running_loop().run_in_executor(
            None, lambda: gmail_service.list_page(db, a, q, ids, limit, page_token)
        )
    except ec.ComposeError as exc:
        raise _err(exc)
    except gmail_service.GmailError as exc:
        raise _err(ec._provider_error(exc))
    return {"account_id": a.id, "from": a.email, "messages": [_summary(m) for m in msgs], "next_page_token": nxt}


@router.get("/accounts/{account_id}/messages/{message_id}")
async def read_message(
    account_id: int, message_id: str, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    """One message to read (text only; attachments are listed by name, never downloaded). The text is the sender's, shown as data."""
    import asyncio

    try:
        a = ec.account_for(db, user, account_id)
        m = await asyncio.get_running_loop().run_in_executor(None, lambda: gmail_service.get_message(db, a, message_id))
    except ec.ComposeError as exc:
        raise _err(exc)
    except gmail_service.GmailError as exc:
        raise _err(ec._provider_error(exc))
    return {
        **_summary(m),
        "cc": m["cc"],
        "reply_to": m["reply_to"],
        "body": m["body"][:20000],
        "attachments": [{"name": x["name"], "size": x["size"]} for x in m["attachments"]],
    }


class ReplyIn(BaseModel):
    email_account_id: int
    body: str = ""
    reply_all: bool = False
    conversation_id: Optional[int] = None


@router.post("/messages/{message_id}/reply")
def reply(message_id: str, body: ReplyIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return ec.out(
            ec.reply_draft(db, user, body.email_account_id, message_id, body.body, body.conversation_id, body.reply_all)
        )
    except ec.ComposeError as exc:
        raise _err(exc)


class ForwardIn(BaseModel):
    email_account_id: int
    to: Union[List[str], str]
    note: str = ""
    conversation_id: Optional[int] = None


@router.post("/messages/{message_id}/forward")
def forward(message_id: str, body: ForwardIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return ec.out(
            ec.forward_draft(db, user, body.email_account_id, message_id, body.to, body.note, body.conversation_id)
        )
    except ec.ComposeError as exc:
        raise _err(exc)


@router.get("/send-records")
def send_records(
    limit: int = Query(50, ge=1, le=200), user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    rows = (
        db.query(EmailSendRecord)
        .filter(EmailSendRecord.user_id == user.id)
        .order_by(EmailSendRecord.id.desc())
        .limit(limit)
    )
    return [ec.record_out(r) for r in rows]


class LegacySend(EmailSend):
    email_account_id: Optional[int] = None


@router.post("/send")
def send_email(email: LegacySend, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Older clients called this and it only logged "sent". It now makes a draft from the chosen account and says so honestly:
    nothing leaves until the draft is approved at POST /email/drafts/{id}/send."""
    try:
        d = ec.create_draft(db, user, email.email_account_id, [email.to_email], [], [], email.subject, email.body)
    except ec.ComposeError as exc:
        raise _err(exc)
    db.add(EmailLog(user_id=user.id, subject=email.subject))
    db.commit()
    return {
        "status": "draft",
        "sent": False,
        "draft_id": d.id,
        "version": d.version,
        "from": d.from_address,
        "to": email.to_email,
        "next": f'POST /email/drafts/{d.id}/send with {{"version": {d.version}, "approve": true}}',
    }


@router.get("/history")
def email_history(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    emails = db.query(EmailLog).filter(EmailLog.user_id == user.id).order_by(EmailLog.id.desc()).all()
    return {"emails": [{"id": email.id, "subject": email.subject} for email in emails]}
