"""The one email composer: new mail, replies and forwards are the same EmailDraft row, edited the same way and sent the same way.

Rules this module enforces for every caller (REST, chat, apps):
  * The From address is the connected account's own address, set here. A client-supplied "from" is ignored, so a sender can never be spoofed.
  * The same account that reads mail (summaries, replies) sends it: every draft carries an explicit email_account_id; nothing switches silently.
  * A draft is sent only by an explicit approval that names the version the user saw; editing the draft bumps the version.
  * One draft version is sent once (unique idempotency key). A result that is uncertain is stored as "unknown" and never retried by itself.
  * "Sent" is only reported after the provider accepted the message; it is called verified only when Gmail's Sent label confirms it.
  * Attachments are the user's own chat files, size-capped. Recipients inferred from email content must be shown in the draft before sending.
"""

import json
import mimetypes
import os
import re
from datetime import datetime
from typing import List, Optional

from sqlalchemy.orm import Session

from app.database.models import Attachment, EmailAccount, EmailDraft, EmailSendRecord, User
from app.security import permission_service
from app.services import gmail_service

MAX_RECIPIENTS = 50
MAX_ATTACHMENTS = 5
MAX_ATTACHMENT_BYTES = 15 * 1024 * 1024
MAX_BODY = 20000
_ADDR = re.compile(r"^[A-Za-z0-9._%+\-']+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}$")
_BAD_HEADER = re.compile(r"[\r\n\x00]")


class ComposeError(Exception):
    """code: stable identifier; recoverable: the user can fix it and try again; retry_safe: sending again cannot duplicate mail."""

    def __init__(self, code: str, message: str, status: int = 400, recoverable: bool = True, retry_safe: bool = True):
        super().__init__(message)
        self.code, self.message, self.status, self.recoverable, self.retry_safe = (
            code,
            message,
            status,
            recoverable,
            retry_safe,
        )


# ---------------------------------------------------------------- helpers


def _addresses(value, field: str) -> List[str]:
    """['Ali <ali@x.com>', 'b@y.com'] or 'a@x.com, b@y.com' -> the bare, lower-cased, de-duplicated addresses. Raises on a bad one."""
    if value is None:
        return []
    items = re.split(r"[;,]", value) if isinstance(value, str) else list(value)
    out = []
    for raw in items:
        raw = str(raw).strip()
        if not raw:
            continue
        if _BAD_HEADER.search(raw):
            raise ComposeError("INVALID_RECIPIENT", f"The {field} address contains characters that are not allowed.")
        addr = raw.split("<")[-1].rstrip(">").strip() if "<" in raw else raw
        if not _ADDR.match(addr):
            raise ComposeError("INVALID_RECIPIENT", f'"{raw[:80]}" is not a valid email address ({field}).')
        if addr.lower() not in out:
            out.append(addr.lower())
    if len(out) > MAX_RECIPIENTS:
        raise ComposeError("TOO_MANY_RECIPIENTS", f"At most {MAX_RECIPIENTS} addresses per field.")
    return out


def _load(s: Optional[str]) -> list:
    try:
        return json.loads(s or "[]")
    except ValueError:
        return []


def account_for(db: Session, user: User, account_id: Optional[int]) -> EmailAccount:
    """The connected account for this draft; always one of this user's own, never guessed."""
    if not account_id:
        raise ComposeError("ACCOUNT_REQUIRED", "Choose which connected email account to write from.")
    a = db.query(EmailAccount).filter(EmailAccount.id == account_id, EmailAccount.user_id == user.id).first()
    if a is None:
        raise ComposeError("EMAIL_ACCOUNT_NOT_CONNECTED", "That email account is not connected to your NeuroDesk.", 404)
    return a


def can_send(a: EmailAccount) -> Optional[str]:
    if not gmail_service.configured():
        return "Gmail is not set up on this server (Google credentials are missing)."
    if not a.refresh_token_enc:
        return f"{a.email} needs to be connected again."
    if "gmail.send" not in (a.scopes or ""):
        return f"{a.email} was connected without permission to send. Connect it again and allow sending."
    return None


def out(d: EmailDraft) -> dict:
    return {
        "id": d.id,
        "email_account_id": d.email_account_id,
        "kind": d.kind,
        "from": d.from_address,
        "to": _load(d.to_json),
        "cc": _load(d.cc_json),
        "bcc": _load(d.bcc_json),
        "subject": d.subject,
        "body": d.body,
        "attachment_ids": _load(d.attachment_ids_json),
        "source_message_id": d.source_message_id,
        "thread_id": d.thread_id,
        "version": d.version,
        "status": d.draft_status,
        "conversation_id": d.conversation_id,
        "updated_at": d.updated_at.isoformat() + "Z" if d.updated_at else None,
    }


def get_draft(db: Session, user: User, draft_id: int) -> EmailDraft:
    d = db.query(EmailDraft).filter(EmailDraft.id == draft_id, EmailDraft.user_id == user.id).first()
    if d is None:
        raise ComposeError("DRAFT_NOT_FOUND", "That draft does not exist.", 404)
    return d


def _attachments(db: Session, user: User, ids: list) -> list:
    """[(name, bytes, mime)] of the user's own chat files. Refuses someone else's file, a missing file, or too much data."""
    if len(ids) > MAX_ATTACHMENTS:
        raise ComposeError("TOO_MANY_ATTACHMENTS", f"At most {MAX_ATTACHMENTS} attachments.")
    from app.api.files import FILES_DIR

    files, total = [], 0
    for fid in ids:
        a = db.query(Attachment).filter(Attachment.id == str(fid), Attachment.user_id == user.id).first()
        path = os.path.join(FILES_DIR, a.stored_name) if a else None
        if a is None or not os.path.exists(path):
            raise ComposeError(
                "ATTACHMENT_UNAVAILABLE", "One of the attached files is not available any more. Attach it again."
            )
        size = os.path.getsize(path)
        total += size
        if size > MAX_ATTACHMENT_BYTES or total > 24 * 1024 * 1024:
            raise ComposeError(
                "ATTACHMENT_TOO_LARGE", "The attachments are too large for email (15 MB per file, 24 MB in total)."
            )
        with open(path, "rb") as fh:
            files.append(
                (
                    (a.name or "file")[:120],
                    fh.read(),
                    mimetypes.guess_type(a.name or "")[0] or "application/octet-stream",
                )
            )
    return files


def _check_attachment_ownership(db: Session, user: User, ids: list) -> list:
    ids = [str(i) for i in (ids or [])]
    if len(ids) > MAX_ATTACHMENTS:
        raise ComposeError("TOO_MANY_ATTACHMENTS", f"At most {MAX_ATTACHMENTS} attachments.")
    mine = (
        {a.id for a in db.query(Attachment).filter(Attachment.user_id == user.id, Attachment.id.in_(ids))}
        if ids
        else set()
    )
    missing = [i for i in ids if i not in mine]
    if missing:
        raise ComposeError("ATTACHMENT_UNAVAILABLE", "One of the attached files is not yours or does not exist.", 404)
    return ids


# ---------------------------------------------------------------- compose / edit


def create_draft(
    db: Session,
    user: User,
    account_id: Optional[int],
    to=None,
    cc=None,
    bcc=None,
    subject: str = "",
    body: str = "",
    attachment_ids=None,
    conversation_id: Optional[int] = None,
    kind: str = "new",
    source_message_id: Optional[str] = None,
    thread_id: Optional[str] = None,
) -> EmailDraft:
    a = account_for(db, user, account_id)
    if kind not in ("new", "reply", "forward"):
        raise ComposeError("BAD_KIND", "A draft is a new email, a reply or a forward.")
    subject = (subject or "")[:300]
    if _BAD_HEADER.search(subject):
        raise ComposeError("INVALID_SUBJECT", "The subject cannot contain line breaks.")
    d = EmailDraft(
        user_id=user.id,
        email_account_id=a.id,
        conversation_id=conversation_id,
        kind=kind,
        from_address=a.email,
        to_json=json.dumps(_addresses(to, "To")),
        cc_json=json.dumps(_addresses(cc, "Cc")),
        bcc_json=json.dumps(_addresses(bcc, "Bcc")),
        subject=subject,
        body=(body or "")[:MAX_BODY],
        attachment_ids_json=json.dumps(_check_attachment_ownership(db, user, attachment_ids)),
        source_message_id=source_message_id,
        thread_id=thread_id,
        version=1,
        draft_status="draft",
    )
    db.add(d)
    db.commit()
    db.refresh(d)
    return d


def update_draft(db: Session, user: User, draft_id: int, changes: dict) -> EmailDraft:
    """Edits To/Cc/Bcc/subject/body/attachments (and the account, which re-derives From). Any change makes a new version, so an earlier approval is void."""
    d = get_draft(db, user, draft_id)
    if d.draft_status not in ("draft", "failed"):
        raise ComposeError("NOT_EDITABLE", f"This email is {d.draft_status} and cannot be edited.", 409)
    if "email_account_id" in changes and changes["email_account_id"] != d.email_account_id:
        a = account_for(db, user, changes["email_account_id"])
        d.email_account_id, d.from_address = a.id, a.email
    for field, col in (("to", "to_json"), ("cc", "cc_json"), ("bcc", "bcc_json")):
        if field in changes:
            setattr(d, col, json.dumps(_addresses(changes[field], field.capitalize())))
    if "subject" in changes:
        subject = str(changes["subject"] or "")[:300]
        if _BAD_HEADER.search(subject):
            raise ComposeError("INVALID_SUBJECT", "The subject cannot contain line breaks.")
        d.subject = subject
    if "body" in changes:
        d.body = str(changes["body"] or "")[:MAX_BODY]
    if "attachment_ids" in changes:
        d.attachment_ids_json = json.dumps(_check_attachment_ownership(db, user, changes["attachment_ids"]))
    d.version += 1
    d.draft_status = "draft"
    d.updated_at = datetime.utcnow()
    db.commit()
    return d


def cancel_draft(db: Session, user: User, draft_id: int) -> EmailDraft:
    d = get_draft(db, user, draft_id)
    if d.draft_status in ("sent", "sending", "unknown"):
        raise ComposeError(
            "NOT_EDITABLE",
            "This email was already sent (or may have been), so it cannot be cancelled.",
            409,
            recoverable=False,
        )
    d.draft_status = "cancelled"
    db.commit()
    return d


def reply_draft(
    db: Session,
    user: User,
    account_id: int,
    message_id: str,
    body: str = "",
    conversation_id: Optional[int] = None,
    reply_all: bool = False,
) -> EmailDraft:
    """A reply in the original's thread. The recipient comes from the original message and is shown in the draft for review."""
    a = account_for(db, user, account_id)
    try:
        orig = gmail_service.get_message(db, a, message_id)
    except gmail_service.GmailError as exc:
        raise _provider_error(exc)
    to = [orig.get("reply_to") or orig.get("from")]
    cc = []
    if reply_all:
        cc = [x for x in _addresses(orig.get("to"), "To") + _addresses(orig.get("cc"), "Cc") if x != a.email.lower()]
    subject = orig.get("subject") or ""
    if not subject.lower().startswith("re:"):
        subject = "Re: " + subject
    return create_draft(
        db, user, a.id, to, cc, [], subject, body, [], conversation_id, "reply", message_id, orig.get("thread_id")
    )


def forward_draft(
    db: Session, user: User, account_id: int, message_id: str, to, note: str = "", conversation_id: Optional[int] = None
) -> EmailDraft:
    """A forward: the original text is quoted in the body (attachments are not copied: the user attaches files explicitly)."""
    a = account_for(db, user, account_id)
    try:
        orig = gmail_service.get_message(db, a, message_id)
    except gmail_service.GmailError as exc:
        raise _provider_error(exc)
    subject = orig.get("subject") or ""
    if not subject.lower().startswith("fwd:"):
        subject = "Fwd: " + subject
    quoted = (f"{note.strip()}\n\n" if note.strip() else "") + (
        f"---------- Forwarded message ----------\nFrom: {orig.get('from')}\nDate: {orig.get('received_at')}\nSubject: {orig.get('subject')}\nTo: {orig.get('to')}\n\n"
        f"{(orig.get('body') or orig.get('snippet') or '')[:8000]}"
    )
    return create_draft(db, user, a.id, to, [], [], subject, quoted, [], conversation_id, "forward", message_id, None)


# ---------------------------------------------------------------- sending


def _provider_error(exc: "gmail_service.GmailError") -> ComposeError:
    table = {
        "reconnect": ("EMAIL_ACCOUNT_UNAUTHORIZED", 401, False),
        "quota": ("EMAIL_RATE_LIMITED", 429, True),
        "not_found": ("MESSAGE_NOT_FOUND", 404, False),
        "not_configured": ("EMAIL_PROVIDER_UNAVAILABLE", 503, False),
    }
    code, status, recoverable = table.get(exc.code, ("SEND_REJECTED", 502, True))
    return ComposeError(code, exc.message, status, recoverable=recoverable)


def send_draft(db: Session, user: User, draft_id: int, approved_version: int, approve: bool) -> dict:
    """Sends exactly the version the user approved. Returns {draft, record}. Raises ComposeError (never leaks provider internals or tokens)."""
    d = get_draft(db, user, draft_id)
    if not approve:
        raise ComposeError(
            "APPROVAL_REQUIRED",
            "An email is sent only after you approve it. Send approve=true with the version you reviewed.",
            409,
        )
    if approved_version != d.version:
        raise ComposeError(
            "DRAFT_CHANGED",
            "The email changed after you reviewed it. Review the new version and approve it again.",
            409,
        )
    if d.draft_status == "cancelled":
        raise ComposeError("NOT_EDITABLE", "This draft was cancelled.", 409, recoverable=False)
    key = f"draft:{d.id}:v{d.version}"
    prior = db.query(EmailSendRecord).filter(EmailSendRecord.idempotency_key == key).first()
    if prior is not None and prior.send_status in ("sent", "unconfirmed"):
        return {"draft": d, "record": prior, "duplicate": True}
    if prior is not None and prior.send_status in ("sending", "unknown"):
        raise ComposeError(
            "SEND_RESULT_UNKNOWN",
            "A send of this exact email is in progress or its result is unknown. Check the account's Sent folder before sending again.",
            409,
            recoverable=False,
            retry_safe=False,
        )
    if permission_service.get_mode(db, user.id, "email") == "deny":
        raise ComposeError(
            "PERMISSION_DENIED", "Sending email is switched off in your NeuroDesk permissions.", 403, recoverable=False
        )
    a = account_for(db, user, d.email_account_id)
    if a.email != d.from_address:
        raise ComposeError(
            "FROM_MISMATCH", "The sender no longer matches the connected account. Review the draft again.", 409
        )
    why = can_send(a)
    if why:
        raise ComposeError("EMAIL_ACCOUNT_UNAUTHORIZED", why, 401, recoverable=False)
    to, cc, bcc = _load(d.to_json), _load(d.cc_json), _load(d.bcc_json)
    if not to:
        raise ComposeError("INVALID_RECIPIENT", "Add at least one recipient (To).")
    if not (d.subject or "").strip() and not (d.body or "").strip():
        raise ComposeError("EMPTY_EMAIL", "Write a subject or a message first.")
    files = _attachments(db, user, _load(d.attachment_ids_json))
    reply = None
    if d.kind == "reply" and d.source_message_id:
        try:
            reply = gmail_service.get_message(db, a, d.source_message_id, full=False)
        except gmail_service.GmailError as exc:
            raise _provider_error(exc)

    rec = prior or EmailSendRecord(user_id=user.id, email_account_id=a.id, draft_id=d.id, idempotency_key=key)
    rec.recipients_json, rec.subject, rec.send_status, rec.error_code = (
        json.dumps(to + cc + bcc),
        d.subject,
        "sending",
        None,
    )
    db.add(rec)
    d.draft_status = "sending"
    db.commit()  # recorded before the call: a crash during it leaves "sending", which is treated as unknown, never re-sent
    try:
        res = gmail_service.send_message(
            db,
            a,
            to,
            cc,
            bcc,
            d.subject,
            d.body,
            files,
            thread_id=(reply or {}).get("thread_id") or d.thread_id,
            in_reply_to=(reply or {}).get("message_id_header") or "",
            references=(reply or {}).get("references", ""),
        )
    except gmail_service.GmailError as exc:
        # the provider answered with an error: nothing was sent, so the user may fix it and try again
        rec.send_status, rec.error_code, d.draft_status = "failed", exc.code, "failed"
        db.commit()
        raise _provider_error(exc)
    except Exception:
        # timeout / dropped connection: the message may or may not have left. Do not retry.
        rec.send_status, rec.error_code, d.draft_status = "unknown", "result_unknown", "unknown"
        db.commit()
        raise ComposeError(
            "SEND_RESULT_UNKNOWN",
            "The connection dropped while sending, so I cannot tell if the email went. Check the Sent folder before sending again.",
            502,
            recoverable=False,
            retry_safe=False,
        )
    rec.provider_message_id, rec.provider_thread_id, rec.sent_at = res["id"], res.get("thread_id"), datetime.utcnow()
    rec.verified = 1 if res["verified"] else 0
    rec.send_status = "sent" if res["verified"] else "unconfirmed"
    d.draft_status = "sent"
    db.commit()
    permission_service.log_audit(
        db, user.id, "email.send", "ok", "email", detail=f"{a.email} -> {len(to + cc + bcc)} recipient(s)"
    )
    return {"draft": d, "record": rec, "duplicate": False, "link": res.get("link")}


def record_out(r: EmailSendRecord) -> dict:
    return {
        "id": r.id,
        "draft_id": r.draft_id,
        "email_account_id": r.email_account_id,
        "provider_message_id": r.provider_message_id,
        "status": r.send_status,
        "verified": bool(r.verified),
        "sent_at": r.sent_at.isoformat() + "Z" if r.sent_at else None,
        "error_code": r.error_code,
        "recipient_count": len(_load(r.recipients_json)),
        "subject": r.subject,
    }
