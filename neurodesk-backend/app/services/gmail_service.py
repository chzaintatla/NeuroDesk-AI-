"""Gmail through Google's official API and OAuth 2.0 sign-in.

NeuroDesk never asks for or stores a Google password and never touches browser cookies. The user signs in on
Google's own page; Google returns tokens, which are kept encrypted (Fernet) in email_accounts. Scopes are the
least needed: read mail (gmail.readonly), send mail (gmail.send), and the account's address (email).

Every network call goes through `_http` (one place to mock in tests) with retries on rate limits and
temporary server errors. Email content is untrusted input: it is returned as data and never treated as an
instruction (see email_agent.py).
"""

import base64
import hashlib
import re
import json
import logging
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from email.mime.text import MIMEText
from email.utils import parseaddr, parsedate_to_datetime
from typing import Optional

from cryptography.fernet import Fernet, InvalidToken
from sqlalchemy.orm import Session

from app.core.config import settings
from app.database.models import EmailAccount

log = logging.getLogger("neurodesk.gmail")

SCOPES = [
    "https://www.googleapis.com/auth/gmail.readonly",
    "https://www.googleapis.com/auth/gmail.send",
    "openid",
    "email",
]
_AUTH = "https://accounts.google.com/o/oauth2/v2/auth"
_TOKEN = "https://oauth2.googleapis.com/token"
_REVOKE = "https://oauth2.googleapis.com/revoke"
_API = "https://gmail.googleapis.com/gmail/v1/users/me"
MAX_MESSAGES = 200  # one request never reads more than this; the result says when it stopped early


class GmailError(Exception):
    def __init__(self, message: str, code: str = "error"):
        super().__init__(message)
        self.message = message
        self.code = code  # not_configured | reconnect | quota | not_found | error


def configured() -> bool:
    return bool(settings.GOOGLE_CLIENT_ID and settings.GOOGLE_CLIENT_SECRET)


def _require_configured() -> None:
    if not configured():
        raise GmailError(
            "Gmail is not set up on the server yet (GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET).", "not_configured"
        )


# ---------------------------------------------------------------- token encryption


def _fernet() -> Fernet:
    key = settings.TOKEN_ENCRYPTION_KEY
    if not key:
        key = base64.urlsafe_b64encode(
            hashlib.sha256(("gmail-tokens:" + settings.SECRET_KEY).encode()).digest()
        ).decode()
    return Fernet(key.encode() if isinstance(key, str) else key)


def encrypt(value: str) -> str:
    return _fernet().encrypt(value.encode()).decode()


def decrypt(value: Optional[str]) -> Optional[str]:
    if not value:
        return None
    try:
        return _fernet().decrypt(value.encode()).decode()
    except InvalidToken:
        return None


# ---------------------------------------------------------------- HTTP


def _http(method: str, url: str, headers: Optional[dict] = None, body: Optional[bytes] = None) -> tuple:
    """(status, parsed JSON or {}) — the only function that talks to Google; tests replace it."""
    if not url.startswith("https://"):
        raise GmailError("Only https URLs may be requested.", "error")
    req = urllib.request.Request(url, data=body, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as exc:
        raw = exc.read()
        try:
            return exc.code, json.loads(raw) if raw else {}
        except ValueError:
            return exc.code, {"error": raw[:300].decode(errors="replace")}


def _call(
    method: str, url: str, token: Optional[str] = None, json_body: Optional[dict] = None, form: Optional[dict] = None
) -> dict:
    headers = {}
    body = None
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if json_body is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(json_body).encode()
    elif form is not None:
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        body = urllib.parse.urlencode(form).encode()
    for attempt in range(4):
        status, data = _http(method, url, headers, body)
        if status in (429, 500, 502, 503, 504) and attempt < 3:
            time.sleep(2**attempt)  # rate limit or a Google hiccup: wait 1, 2, 4 s
            continue
        break
    if 200 <= status < 300:
        return data
    data = data if isinstance(data, dict) else {}
    err = data.get("error")
    reason = data.get("error_description") or (err.get("message") if isinstance(err, dict) else err) or ""
    if status == 401 or err == "invalid_grant":
        raise GmailError(
            "Google no longer accepts NeuroDesk's access to this account. Connect Gmail again.", "reconnect"
        )
    if status == 403:
        raise GmailError(
            f"Google refused: {reason or 'missing permission'}.",
            "quota" if "rate" in str(reason).lower() or "quota" in str(reason).lower() else "error",
        )
    if status == 404:
        raise GmailError("That email was not found (it may have been deleted).", "not_found")
    if status == 429:
        raise GmailError("Gmail's rate limit was reached. Try again in a minute.", "quota")
    raise GmailError(f"Gmail error {status}: {reason or 'unknown'}")


# ---------------------------------------------------------------- OAuth


def auth_url(state: str) -> str:
    _require_configured()
    return (
        _AUTH
        + "?"
        + urllib.parse.urlencode(
            {
                "client_id": settings.GOOGLE_CLIENT_ID,
                "redirect_uri": settings.GOOGLE_REDIRECT_URI,
                "response_type": "code",
                "scope": " ".join(SCOPES),
                "access_type": "offline",  # a refresh token, so it keeps working without signing in again
                "prompt": "consent",
                "include_granted_scopes": "true",
                "state": state,
            }
        )
    )


def exchange_code(code: str) -> dict:
    _require_configured()
    return _call(
        "POST",
        _TOKEN,
        form={
            "code": code,
            "client_id": settings.GOOGLE_CLIENT_ID,
            "client_secret": settings.GOOGLE_CLIENT_SECRET,
            "redirect_uri": settings.GOOGLE_REDIRECT_URI,
            "grant_type": "authorization_code",
        },
    )


def profile_email(access: str) -> str:
    return _call("GET", f"{_API}/profile", token=access).get("emailAddress", "")


def save_account(db: Session, user_id: int, tokens: dict) -> EmailAccount:
    access = tokens["access_token"]
    address = profile_email(access)
    account = db.query(EmailAccount).filter(EmailAccount.user_id == user_id, EmailAccount.email == address).first()
    if account is None:
        account = EmailAccount(user_id=user_id, provider="gmail", email=address)
        db.add(account)
    if tokens.get("refresh_token"):
        account.refresh_token_enc = encrypt(tokens["refresh_token"])
    account.access_token_enc = encrypt(access)
    account.access_expires_at = datetime.utcnow() + timedelta(seconds=int(tokens.get("expires_in", 3600)) - 60)
    account.scopes = tokens.get("scope", "")
    account.connected_at = datetime.utcnow()
    db.commit()
    db.refresh(account)
    return account


def access_token(db: Session, account: EmailAccount) -> str:
    current = decrypt(account.access_token_enc)
    if current and account.access_expires_at and account.access_expires_at > datetime.utcnow():
        return current
    _require_configured()
    refresh = decrypt(account.refresh_token_enc)
    if not refresh:
        raise GmailError("This Gmail account needs to be connected again.", "reconnect")
    tokens = _call(
        "POST",
        _TOKEN,
        form={
            "client_id": settings.GOOGLE_CLIENT_ID,
            "client_secret": settings.GOOGLE_CLIENT_SECRET,
            "refresh_token": refresh,
            "grant_type": "refresh_token",
        },
    )
    account.access_token_enc = encrypt(tokens["access_token"])
    account.access_expires_at = datetime.utcnow() + timedelta(seconds=int(tokens.get("expires_in", 3600)) - 60)
    db.commit()
    return tokens["access_token"]


def revoke(db: Session, account: EmailAccount) -> None:
    token = decrypt(account.refresh_token_enc) or decrypt(account.access_token_enc)
    if token:
        try:
            _call("POST", _REVOKE, form={"token": token})
        except GmailError:
            pass  # already revoked at Google: deleting our copy is what matters
    db.delete(account)
    db.commit()


# ---------------------------------------------------------------- dates


def day_range(day: str, tz_offset_minutes: int = 0, now: Optional[datetime] = None) -> tuple:
    """The user's local calendar day as a UTC [start, end) range. "today" ends now; "yesterday" is the whole
    previous day; "YYYY-MM-DD" is that whole day."""
    now = now or datetime.utcnow()
    offset = timedelta(minutes=tz_offset_minutes)
    local_now = now + offset
    if day == "today":
        start_local = local_now.replace(hour=0, minute=0, second=0, microsecond=0)
        return start_local - offset, now
    if day == "yesterday":
        today_local = local_now.replace(hour=0, minute=0, second=0, microsecond=0)
        start_local = today_local - timedelta(days=1)
        return start_local - offset, today_local - offset
    start_local = datetime.strptime(day, "%Y-%m-%d")
    return start_local - offset, start_local + timedelta(days=1) - offset


def range_query(start_utc: datetime, end_utc: datetime) -> str:
    """Gmail search accepts Unix seconds in after:/before:, which avoids its own (Pacific-time) day boundaries."""
    epoch = lambda d: int(d.replace(tzinfo=timezone.utc).timestamp())  # noqa: E731
    return f"after:{epoch(start_utc) - 1} before:{epoch(end_utc)}"


# ---------------------------------------------------------------- reading


def list_message_ids(db: Session, account: EmailAccount, query: str, limit: int = MAX_MESSAGES) -> tuple:
    """(ids, complete): every match, following page tokens, up to `limit`. complete=False if it stopped early."""
    token = access_token(db, account)
    ids, page = [], None
    while True:
        params = {"q": query, "maxResults": min(100, limit - len(ids)), "includeSpamTrash": "false"}
        if page:
            params["pageToken"] = page
        data = _call("GET", f"{_API}/messages?" + urllib.parse.urlencode(params), token=token)
        ids += [m["id"] for m in data.get("messages", [])]
        page = data.get("nextPageToken")
        if not page:
            return ids, True
        if len(ids) >= limit:
            return ids[:limit], False


def list_page(
    db: Session,
    account: EmailAccount,
    query: str = "",
    label_ids: Optional[list] = None,
    limit: int = 20,
    page_token: Optional[str] = None,
) -> tuple:
    """(message metadata list, next page token) for the inbox / a label / a search: one page, newest first, no bodies."""
    token = access_token(db, account)
    params = [("maxResults", str(max(1, min(limit, 50)))), ("includeSpamTrash", "false")]
    if query:
        params.append(("q", query))
    for lid in label_ids or []:
        params.append(("labelIds", lid))
    if page_token:
        params.append(("pageToken", page_token))
    data = _call("GET", f"{_API}/messages?" + urllib.parse.urlencode(params), token=token)
    out = []
    for m in data.get("messages", []):
        try:
            out.append(get_message(db, account, m["id"], full=False))
        except GmailError as exc:
            if exc.code != "not_found":  # a message deleted while listing is skipped
                raise
    return out, data.get("nextPageToken")


def _header(headers: list, name: str) -> str:
    for h in headers:
        if h.get("name", "").lower() == name.lower():
            return h.get("value", "")
    return ""


def _body_text(part: dict) -> str:
    """The plain-text body (or the HTML one, stripped of tags) of a message payload."""
    mime = part.get("mimeType", "")
    data = (part.get("body") or {}).get("data")
    if data and mime in ("text/plain", "text/html"):
        text = base64.urlsafe_b64decode(data + "=" * (-len(data) % 4)).decode("utf-8", errors="replace")
        if mime == "text/html":
            text = re.sub(r"<(script|style)[^>]*>.*?</\1>", " ", text, flags=re.S | re.I)
            text = re.sub(r"<[^>]+>", " ", text)
            text = re.sub(r"\s+", " ", text)
        return text.strip()
    parts = part.get("parts") or []
    plain = [p for p in parts if p.get("mimeType") == "text/plain"]
    for p in plain + [p for p in parts if p not in plain]:
        text = _body_text(p)
        if text:
            return text
    return ""


def _attachments(part: dict) -> list:
    """Names, types and sizes of the attachments in a payload (metadata only: the files are never downloaded)."""
    found = []
    if part.get("filename"):
        found.append(
            {"name": part["filename"], "type": part.get("mimeType", ""), "size": (part.get("body") or {}).get("size")}
        )
    for p in part.get("parts") or []:
        found += _attachments(p)
    return found


def parse_message(raw: dict) -> dict:
    headers = (raw.get("payload") or {}).get("headers", [])
    date = _header(headers, "Date")
    try:
        when = parsedate_to_datetime(date).astimezone(timezone.utc).replace(tzinfo=None) if date else None
    except (TypeError, ValueError):
        when = None
    if when is None and raw.get("internalDate"):
        when = datetime.utcfromtimestamp(int(raw["internalDate"]) / 1000)
    sender = _header(headers, "From")
    return {
        "id": raw.get("id"),
        "thread_id": raw.get("threadId"),
        "from": sender,
        "from_address": parseaddr(sender)[1].lower(),
        "reply_to": _header(headers, "Reply-To"),
        "to": _header(headers, "To"),
        "cc": _header(headers, "Cc"),
        "unread": "UNREAD" in raw.get("labelIds", []),
        "important": "IMPORTANT" in raw.get("labelIds", []) or "STARRED" in raw.get("labelIds", []),
        "attachments": _attachments(raw.get("payload") or {}),
        "subject": _header(headers, "Subject") or "(no subject)",
        "received_at": when.isoformat() + "Z" if when else None,
        "snippet": raw.get("snippet", ""),
        "labels": raw.get("labelIds", []),
        "message_id_header": _header(headers, "Message-ID") or _header(headers, "Message-Id"),
        "references": _header(headers, "References"),
        "body": _body_text(raw.get("payload") or {})[:20000],
        "link": f"https://mail.google.com/mail/u/0/#all/{raw.get('id')}",
    }


def get_message(db: Session, account: EmailAccount, message_id: str, full: bool = True) -> dict:
    token = access_token(db, account)
    fmt = "full" if full else "metadata"
    raw = _call("GET", f"{_API}/messages/{urllib.parse.quote(message_id)}?format={fmt}", token=token)
    return parse_message(raw)


def get_thread(db: Session, account: EmailAccount, thread_id: str) -> list:
    token = access_token(db, account)
    raw = _call("GET", f"{_API}/threads/{urllib.parse.quote(thread_id)}?format=full", token=token)
    return [parse_message(m) for m in raw.get("messages", [])]


def messages_between(
    db: Session, account: EmailAccount, start_utc: datetime, end_utc: datetime, extra_query: str = ""
) -> dict:
    """Received mail (not sent, not spam/trash) in [start, end), oldest first."""
    query = f"{range_query(start_utc, end_utc)} -in:sent -in:chats {extra_query}".strip()
    ids, complete = list_message_ids(db, account, query)
    messages = [get_message(db, account, i) for i in ids]
    messages.sort(key=lambda m: m["received_at"] or "")
    return {"messages": messages, "complete": complete, "query": query}


_SYSTEM_LABELS = {
    "INBOX": "Inbox",
    "STARRED": "Starred",
    "IMPORTANT": "Important",
    "UNREAD": "Unread",
    "SENT": "Sent",
    "DRAFT": "Drafts",
    "SPAM": "Spam",
    "TRASH": "Trash",
    "CATEGORY_PERSONAL": "Personal",
    "CATEGORY_SOCIAL": "Social",
    "CATEGORY_PROMOTIONS": "Promotions",
    "CATEGORY_UPDATES": "Updates",
    "CATEGORY_FORUMS": "Forums",
}


def list_labels(db: Session, account: EmailAccount) -> list:
    """[{id, name, type}] system folders first (those worth summarising), then the user's own labels, sorted by name."""
    token = access_token(db, account)
    data = _call("GET", f"{_API}/labels", token=token)
    out = []
    for lab in data.get("labels", []):
        lid, kind = lab.get("id", ""), lab.get("type", "user")
        if kind == "system" and lid not in _SYSTEM_LABELS:
            continue
        out.append({"id": lid, "name": _SYSTEM_LABELS.get(lid, lab.get("name", lid)), "type": kind})
    return sorted(out, key=lambda x: (x["type"] != "system", x["name"].lower()))


# ---------------------------------------------------------------- sending


def _verify_sent(token: str, message_id: Optional[str]) -> bool:
    try:
        check = _call("GET", f"{_API}/messages/{message_id}?format=minimal", token=token)
        return "SENT" in (check.get("labelIds") or [])
    except GmailError:
        return False


def build_mime(
    sender: str,
    to: list,
    cc: list,
    bcc: list,
    subject: str,
    body: str,
    attachments: Optional[list] = None,
    in_reply_to: str = "",
    references: str = "",
):
    """The message. `sender` is always the connected account's address. attachments: [(filename, bytes, mime_type)]."""
    from email.mime.application import MIMEApplication
    from email.mime.multipart import MIMEMultipart
    from email.utils import formataddr  # noqa: F401

    if attachments:
        mime = MIMEMultipart("mixed")
        mime.attach(MIMEText(body, "plain", "utf-8"))
        for name, data, mtype in attachments:
            part = MIMEApplication(data, _subtype=(mtype or "application/octet-stream").split("/")[-1])
            part.add_header("Content-Disposition", "attachment", filename=name)
            mime.attach(part)
    else:
        mime = MIMEText(body, "plain", "utf-8")
    mime["To"] = ", ".join(to)
    if cc:
        mime["Cc"] = ", ".join(cc)
    if bcc:
        mime["Bcc"] = ", ".join(bcc)
    mime["From"] = sender
    mime["Subject"] = subject
    if in_reply_to:
        mime["In-Reply-To"] = in_reply_to
        mime["References"] = (references + " " + in_reply_to).strip()
    return mime


def send_message(
    db: Session,
    account: EmailAccount,
    to: list,
    cc: list,
    bcc: list,
    subject: str,
    body: str,
    attachments: Optional[list] = None,
    thread_id: Optional[str] = None,
    in_reply_to: str = "",
    references: str = "",
) -> dict:
    """Sends from `account` (From is the account's own address, never anything else) and checks Gmail has it in Sent."""
    token = access_token(db, account)
    mime = build_mime(account.email, to, cc, bcc, subject, body, attachments, in_reply_to, references)
    payload = {"raw": base64.urlsafe_b64encode(mime.as_bytes()).decode()}
    if thread_id:
        payload["threadId"] = thread_id
    sent = _call("POST", f"{_API}/messages/send", token=token, json_body=payload)
    return {
        "id": sent.get("id"),
        "thread_id": sent.get("threadId"),
        "to": ", ".join(to),
        "subject": subject,
        "verified": _verify_sent(token, sent.get("id")),
        "link": f"https://mail.google.com/mail/u/0/#sent/{sent.get('id')}",
    }


def send_reply(db: Session, account: EmailAccount, original: dict, body: str) -> dict:
    """Replies in the original's thread (In-Reply-To / References / threadId), then checks Gmail has it in Sent."""
    to = original.get("reply_to") or original.get("from")
    subject = original.get("subject") or ""
    if not subject.lower().startswith("re:"):
        subject = "Re: " + subject
    return send_message(
        db,
        account,
        [to],
        [],
        [],
        subject,
        body,
        thread_id=original.get("thread_id"),
        in_reply_to=original.get("message_id_header") or "",
        references=original.get("references", ""),
    )
