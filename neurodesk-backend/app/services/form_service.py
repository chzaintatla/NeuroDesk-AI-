"""Form automation: fill a web form in the chat's browser profile, review it, and submit only after approval.

Built on browser_chat (the same browser session, extension and task pipeline). The steps are tasks for the PC:
  navigate → form_schema (read the form) → form_fill / form_attach (fill, never submit) → form_schema (read back,
  validate) → review in chat or the app → approval of that exact draft → form_schema (re-check) → form_nav submit
  → verify the page.

The state lives in PostgreSQL (FormSession.workflow_status); WebSocket events only announce changes. A session can
only move along TRANSITIONS; the approval is a hash of the draft (field values, files, form address and version) and is
one-time: any change to a field or file invalidates it, and the backend re-checks the hash at submit time.
"""

import asyncio
import hashlib
import ipaddress
import json
import logging
import re
import socket
import uuid
from datetime import datetime, timedelta
from typing import Optional
from urllib.parse import urlparse

from sqlalchemy.orm import Session

from app.database.models import (
    Attachment,
    Command,
    Conversation,
    FormApproval,
    FormAttachment,
    FormField,
    FormSession,
    Message,
    User,
)
from app.services import form_mapper, form_values, form_vault
from app.websocket.manager import manager

log = logging.getLogger(__name__)

ALLOW_LOCAL = False  # tests with a local form turn this on; never on the server
APPROVAL_MINUTES = 30
MAX_FIELDS = 150
MAX_FILES_PER_FORM = 5
MAX_FIX_TRIES = 2  # automatic re-reads after the site rejects a submission, then the user takes over
ALLOWED_PORTS = {None, 80, 443, 8080, 8443}

STATES = [
    "CREATED",
    "URL_VALIDATION",
    "OPENING_FORM",
    "DISCOVERING_FIELDS",
    "MAPPING_FIELDS",
    "WAITING_FOR_USER_INPUT",
    "WAITING_FOR_FILES",
    "FILLING_FORM",
    "VALIDATING_FORM",
    "WAITING_FOR_PAGE_CONFIRMATION",
    "NAVIGATING_NEXT_PAGE",
    "READY_FOR_REVIEW",
    "WAITING_FOR_APPROVAL",
    "APPROVAL_INVALIDATED",
    "SUBMITTING",
    "VERIFYING_SUBMISSION",
    "COMPLETED",
    "VALIDATION_FAILED",
    "SUBMISSION_FAILED",
    "RESULT_UNKNOWN",
    "BLOCKED",
    "CANCELLED",
]
TERMINAL = {"COMPLETED", "CANCELLED", "BLOCKED", "SUBMISSION_FAILED"}
_EDITABLE = [
    "MAPPING_FIELDS",
    "WAITING_FOR_USER_INPUT",
    "WAITING_FOR_FILES",
    "FILLING_FORM",
    "VALIDATING_FORM",
    "WAITING_FOR_PAGE_CONFIRMATION",
    "READY_FOR_REVIEW",
    "WAITING_FOR_APPROVAL",
    "APPROVAL_INVALIDATED",
    "VALIDATION_FAILED",
]
TRANSITIONS = {
    "CREATED": ["URL_VALIDATION", "CANCELLED"],
    "URL_VALIDATION": ["OPENING_FORM", "BLOCKED", "CANCELLED"],
    "OPENING_FORM": ["DISCOVERING_FIELDS", "BLOCKED", "CANCELLED"],
    "DISCOVERING_FIELDS": ["MAPPING_FIELDS", "BLOCKED", "CANCELLED"],
    "MAPPING_FIELDS": ["WAITING_FOR_USER_INPUT", "WAITING_FOR_FILES", "FILLING_FORM", "BLOCKED", "CANCELLED"],
    "WAITING_FOR_USER_INPUT": ["MAPPING_FIELDS", "WAITING_FOR_FILES", "FILLING_FORM", "CANCELLED", "BLOCKED"],
    "WAITING_FOR_FILES": ["MAPPING_FIELDS", "WAITING_FOR_USER_INPUT", "FILLING_FORM", "CANCELLED", "BLOCKED"],
    "FILLING_FORM": [
        "VALIDATING_FORM",
        "DISCOVERING_FIELDS",
        "WAITING_FOR_USER_INPUT",
        "BLOCKED",
        "CANCELLED",
        "VALIDATION_FAILED",
    ],
    "VALIDATING_FORM": [
        "WAITING_FOR_PAGE_CONFIRMATION",
        "NAVIGATING_NEXT_PAGE",
        "READY_FOR_REVIEW",
        "WAITING_FOR_USER_INPUT",
        "WAITING_FOR_FILES",
        "VALIDATION_FAILED",
        "BLOCKED",
        "CANCELLED",
        "FILLING_FORM",
        "DISCOVERING_FIELDS",
    ],
    "WAITING_FOR_PAGE_CONFIRMATION": [
        "NAVIGATING_NEXT_PAGE",
        "FILLING_FORM",
        "VALIDATING_FORM",
        "WAITING_FOR_USER_INPUT",
        "WAITING_FOR_FILES",
        "CANCELLED",
        "BLOCKED",
    ],
    "NAVIGATING_NEXT_PAGE": ["DISCOVERING_FIELDS", "VALIDATION_FAILED", "BLOCKED", "CANCELLED"],
    "READY_FOR_REVIEW": [
        "WAITING_FOR_APPROVAL",
        "FILLING_FORM",
        "WAITING_FOR_USER_INPUT",
        "WAITING_FOR_FILES",
        "CANCELLED",
        "BLOCKED",
        "VALIDATING_FORM",
    ],
    "WAITING_FOR_APPROVAL": [
        "SUBMITTING",
        "APPROVAL_INVALIDATED",
        "READY_FOR_REVIEW",
        "FILLING_FORM",
        "CANCELLED",
        "BLOCKED",
        "VALIDATING_FORM",
    ],
    "APPROVAL_INVALIDATED": [
        "READY_FOR_REVIEW",
        "WAITING_FOR_APPROVAL",
        "FILLING_FORM",
        "VALIDATING_FORM",
        "WAITING_FOR_USER_INPUT",
        "WAITING_FOR_FILES",
        "CANCELLED",
    ],
    "SUBMITTING": [
        "VERIFYING_SUBMISSION",
        "APPROVAL_INVALIDATED",
        "RESULT_UNKNOWN",
        "SUBMISSION_FAILED",
        "BLOCKED",
        "CANCELLED",
    ],
    "VERIFYING_SUBMISSION": ["COMPLETED", "VALIDATION_FAILED", "SUBMISSION_FAILED", "RESULT_UNKNOWN", "BLOCKED"],
    "VALIDATION_FAILED": [
        "FILLING_FORM",
        "VALIDATING_FORM",
        "WAITING_FOR_USER_INPUT",
        "READY_FOR_REVIEW",
        "CANCELLED",
        "BLOCKED",
    ],
    "RESULT_UNKNOWN": ["COMPLETED", "SUBMISSION_FAILED", "VALIDATION_FAILED", "CANCELLED"],
    "COMPLETED": [],
    "SUBMISSION_FAILED": [],
    "BLOCKED": [],
    "CANCELLED": [],
}


class FormError(Exception):
    def __init__(self, code: str, message: str, status: int = 400):
        super().__init__(message)
        self.code, self.message, self.status = code, message, status


# ---------------------------------------------------------------- URL safety


def validate_url(url: str, resolve: bool = True) -> str:
    """http(s) only, no credentials, no local / private / metadata destinations (checked on the IPs the name resolves to)."""
    raw = (url or "").strip()
    if not raw or len(raw) > 2000 or re.search(r"[\s\x00-\x1f]", raw):
        raise FormError("bad_url", "That is not a valid web address.")
    u = urlparse(raw)
    if u.scheme not in ("http", "https") or not u.hostname:
        raise FormError("bad_url", "Only http and https form addresses are supported.")
    if u.username or u.password:
        raise FormError("bad_url", "Addresses with a user name or password in them are not allowed.")
    host = u.hostname.lower().rstrip(".")
    if ALLOW_LOCAL:
        return raw
    try:
        port = u.port
    except ValueError:
        raise FormError("bad_url", "That address has an invalid port.")
    if port not in ALLOWED_PORTS:
        raise FormError("blocked_destination", "Only the standard web ports are allowed for forms.")
    if host in ("localhost", "metadata.google.internal") or host.endswith(
        (".local", ".internal", ".localhost", ".lan", ".home", ".corp")
    ):
        raise FormError("blocked_destination", "Forms on this computer or on a private network are not supported.")
    ips = []
    try:
        ips = [ipaddress.ip_address(host)]
    except ValueError:
        if resolve:
            try:
                ips = [ipaddress.ip_address(i[4][0]) for i in socket.getaddrinfo(host, None)]
            except (socket.gaierror, ValueError):
                raise FormError("unreachable", f"The address {host} could not be found.")
    for ip in ips:
        if (
            ip.is_private
            or ip.is_loopback
            or ip.is_link_local
            or ip.is_reserved
            or ip.is_multicast
            or ip.is_unspecified
            or str(ip) == "169.254.169.254"
        ):
            raise FormError("blocked_destination", "Forms on this computer or on a private network are not supported.")
    return raw


# ---------------------------------------------------------------- helpers


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9]+", " ", (s or "").lower()).strip()


def _j(v):
    return json.dumps(v, ensure_ascii=False)


def _load(s: Optional[str], default=None):
    try:
        return json.loads(s) if s else default
    except ValueError:
        return default


def meta_of(f: FormField) -> dict:
    return _load(f.field_metadata_json, {}) or {}


def value_of(f: FormField):
    return _load(f.proposed_value_json, None)


def fields_of(db: Session, s: FormSession) -> list:
    return db.query(FormField).filter(FormField.session_id == s.id).order_by(FormField.position, FormField.id).all()


def attachments_of(db: Session, s: FormSession) -> list:
    return db.query(FormAttachment).filter(FormAttachment.session_id == s.id).order_by(FormAttachment.id).all()


def is_sensitive(f: FormField) -> bool:
    m = meta_of(f)
    return (
        bool(m.get("sensitive"))
        or f.field_type == "password"
        or bool(re.search(r"password|card number|cvv|cvc|security code|one.time", f.label or "", re.I))
    )


def display_value(f: FormField) -> str:
    if is_sensitive(f):
        return "(not filled by NeuroDesk)"
    v = value_of(f)
    if v in (None, "", []):
        return "—"
    if isinstance(v, bool):
        return "✓ yes" if v else "no"
    if isinstance(v, list):
        return ", ".join(map(str, v))
    return str(v)


def draft_hash(db: Session, s: FormSession) -> str:
    fields = [(f.stable_key, value_of(f)) for f in fields_of(db, s)]
    files = [
        (
            a.field_key,
            a.original_filename,
            a.file_size,
            a.source,
            a.attachment_id or hashlib.sha256((a.pc_path or "").encode()).hexdigest(),
        )
        for a in attachments_of(db, s)
        if a.upload_status != "failed"
    ]
    body = {
        "domain": s.domain,
        "url": (s.form_url or "").split("#")[0],
        "version": s.draft_version,
        "fields": fields,
        "files": files,
    }
    return hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False, default=str).encode()).hexdigest()


async def event(user_id: int, s: FormSession, kind: str, **details) -> None:
    """A change announced to the user's devices. Never carries field values."""
    try:
        await manager.broadcast_to_user(
            {
                "type": kind,
                "payload": {
                    "event_id": uuid.uuid4().hex,
                    "session_id": s.id,
                    "task_id": s.task_id,
                    "conversation_id": s.conversation_id,
                    "status": s.workflow_status,
                    "draft_version": s.draft_version,
                    "schema": 1,
                    "at": datetime.utcnow().isoformat() + "Z",
                    **details,
                },
            },
            user_id,
        )
    except Exception:
        log.exception("form event failed")


_EVENT_FOR = {
    "DISCOVERING_FIELDS": "form.discovery.started",
    "WAITING_FOR_USER_INPUT": "form.input.required",
    "WAITING_FOR_FILES": "form.attachment.required",
    "FILLING_FORM": "form.filling.started",
    "READY_FOR_REVIEW": "form.review.ready",
    "WAITING_FOR_APPROVAL": "form.approval.received",
    "APPROVAL_INVALIDATED": "form.approval.invalidated",
    "SUBMITTING": "form.submission.started",
    "COMPLETED": "form.submission.completed",
    "SUBMISSION_FAILED": "form.submission.failed",
    "RESULT_UNKNOWN": "form.result.unknown",
    "CANCELLED": "form.session.cancelled",
    "VALIDATION_FAILED": "form.validation.completed",
    "WAITING_FOR_PAGE_CONFIRMATION": "form.page.review_ready",
    "NAVIGATING_NEXT_PAGE": "form.page.navigation_started",
    "OPENING_FORM": "form.session.created",
}


async def set_status(db: Session, s: FormSession, new: str, reason: Optional[str] = None) -> None:
    if new == s.workflow_status:
        return
    if new not in TRANSITIONS.get(s.workflow_status, []):
        raise FormError("bad_transition", f"A form in state {s.workflow_status} cannot go to {new}.", 409)
    s.workflow_status = new
    s.status_reason = (reason or "")[:500] or None
    s.updated_at = datetime.utcnow()
    db.commit()
    if new in _EVENT_FOR:
        await event(s.user_id, s, _EVENT_FOR[new])


def invalidate_approvals(db: Session, s: FormSession, reason: str) -> bool:
    n = 0
    for a in db.query(FormApproval).filter(FormApproval.session_id == s.id, FormApproval.approval_status == "active"):
        a.approval_status, a.invalidated_at, a.invalidated_reason = "invalidated", datetime.utcnow(), reason[:100]
        n += 1
    s.approved_draft_hash = None
    s.approval_timestamp = None
    db.commit()
    return bool(n)


async def bump_draft(db: Session, s: FormSession, reason: str) -> bool:
    """A field or file changed: a new draft version, and any approval of the old one is void."""
    s.draft_version += 1
    had = invalidate_approvals(db, s, reason)
    db.commit()
    if had and s.workflow_status in ("WAITING_FOR_APPROVAL", "READY_FOR_REVIEW"):
        if s.workflow_status == "READY_FOR_REVIEW":
            return had
        await set_status(db, s, "APPROVAL_INVALIDATED", reason)
        await event(s.user_id, s, "form.approval.invalidated", reason=reason)
    return had


# ---------------------------------------------------------------- mapping (what the user said → form fields)

_SYN = {
    "name": ("full name", "name", "your name", "applicant name", "candidate name"),
    "email": ("email", "e mail", "email address", "mail"),
    "phone": ("phone", "mobile", "contact number", "telephone", "cell", "whatsapp"),
    "city": ("city", "town"),
    "address": ("address", "street"),
    "dob": ("date of birth", "birth date", "dob", "birthday"),
}
_EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
_PHONE = re.compile(r"(?<![\w@])(\+?\d[\d\s().-]{6,17}\d)(?![\w@])")
_PAIR = re.compile(r"^\s*(?:[-*•]\s*)?(?P<label>[^:=\n]{2,80}?)\s*[:=]\s*(?P<value>.+?)\s*$")


def match_field(fields: list, label: str) -> tuple:
    """(field, "exact" | "semantic") — exact label first, then a label that contains it, then a known synonym."""
    want = _norm(label)
    if not want:
        return None, None
    fill = [f for f in fields if f.field_type != "file"]
    for f in fill:
        if _norm(f.label).rstrip(" *") == want or _norm(f.stable_key) == want:
            return f, "exact"
    hits = [
        f for f in fill if want in _norm(f.label) or _norm(f.label).rstrip(" *") in want and len(_norm(f.label)) > 3
    ]
    if len(hits) == 1:
        return hits[0], "semantic"
    for group in _SYN.values():
        if want in group:
            syn = [f for f in fill if any(w in _norm(f.label) for w in group)]
            if len(syn) == 1:
                return syn[0], "semantic"
    return None, None


def parse_answers(text: str, fields: list) -> dict:
    """{field key: (value, confidence)} from "label: value" lines, and a lone email / phone number for the one matching
    field. Whatever cannot be matched is returned under "_unmatched" — never guessed."""
    out, unmatched = {}, []
    for line in re.split(r"\n|;", text or ""):
        m = _PAIR.match(line)
        if not m or re.match(r"^(https?|ftp)$", m.group("label").strip(), re.I):
            continue
        f, conf = match_field(fields, m.group("label"))
        if f is None:
            unmatched.append(m.group("label").strip())
            continue
        out[f.stable_key] = (_coerce(f, m.group("value").strip().strip("\"'")), conf)
    emails = _EMAIL.findall(text or "")
    if len(emails) == 1 and not any(k for k in out if "email" in k):
        cand = [
            f
            for f in fields
            if (f.field_type == "email" or "email" in _norm(f.label)) and f.stable_key not in out and not value_of(f)
        ]
        if len(cand) == 1:
            out[cand[0].stable_key] = (emails[0], "semantic")
    return {"values": out, "_unmatched": unmatched}


def _coerce(f: FormField, raw: str):
    t = f.field_type
    if t == "checkbox":
        return bool(re.match(r"^(yes|true|checked|on|agree|1|y)$", raw, re.I))
    if t in ("checkbox_group", "multiselect"):
        return [x.strip() for x in re.split(r",|\band\b", raw) if x.strip()]
    return raw


def _fit_option(f: FormField, v):
    """The form's own spelling of a choice, or None."""
    opts = meta_of(f).get("options") or []
    for o in opts:
        if _norm(o) == _norm(str(v)):
            return o
    hits = [o for o in opts if _norm(str(v)) and _norm(str(v)) in _norm(o)]
    if len(hits) == 1:
        return hits[0]
    return form_values.fuzzy_option(opts, v)  # a close spelling; never a guess between two options


# ---------------------------------------------------------------- local validation

_EMAIL_OK = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


def validate(db: Session, s: FormSession) -> dict:
    """Per field: valid | invalid | manual | unknown, from what the form exposes. This is what the browser can know;
    the website's server may still reject the submission."""
    atts = {a.field_key for a in attachments_of(db, s) if a.upload_status != "failed"}
    problems = []
    for f in fields_of(db, s):
        m, v = meta_of(f), value_of(f)
        status, why = "valid", None
        if is_sensitive(f):
            status, why = "manual", "Enter this yourself in the browser."
        elif m.get("unsupported"):
            status, why = "manual", f"This control ({m['unsupported']}) must be filled by hand."
        elif f.field_type == "file":
            if f.required and f.stable_key not in atts:
                status, why = "invalid", "A file is required."
            elif f.stable_key not in atts:
                status = "unknown"
        elif v in (None, "", []) and f.field_type != "checkbox":
            status, why = ("invalid", "Required.") if f.required else ("unknown", None)
        elif f.field_type == "checkbox" and f.required and not v:
            status, why = "invalid", "This must be ticked."
        elif f.field_type in ("select", "radio", "listbox") and not _fit_option(f, v):
            status, why = "invalid", "Not one of the choices: " + ", ".join((m.get("options") or [])[:8])
        elif f.field_type in ("checkbox_group", "multiselect") and any(not _fit_option(f, x) for x in (v or [])):
            status, why = "invalid", "Not all of these are choices: " + ", ".join((m.get("options") or [])[:8])
        elif f.field_type == "email" and not _EMAIL_OK.match(str(v)):
            status, why = "invalid", "This is not an email address."
        elif f.field_type == "tel" and not re.fullmatch(r"\+?[\d\s().-]{7,20}", str(v)):
            status, why = "invalid", "This does not look like a phone number."
        elif f.field_type == "number" and not re.fullmatch(r"-?\d+(\.\d+)?", str(v)):
            status, why = "invalid", "This is not a number."
        elif f.field_type == "date" and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(v)):
            status, why = "invalid", "Use the date as YYYY-MM-DD."
        elif m.get("max_length") and len(str(v)) > int(m["max_length"]):
            status, why = "invalid", f"Too long ({len(str(v))} of {m['max_length']} characters)."
        elif m.get("pattern") and f.field_type not in ("tel",):
            try:
                if not re.fullmatch(m["pattern"], str(v)):
                    status, why = "invalid", "Does not match the format the form asks for."
            except re.error:
                pass
        elif m.get("page_error"):
            status, why = "invalid", m["page_error"]
        f.validation_status = status
        if why:
            m["why"] = why
        else:
            m.pop("why", None)
        f.field_metadata_json = _j(m)
        if status == "invalid":
            problems.append(f.label)
    db.commit()
    return {"problems": problems}


def risk_flags(fields_meta: list, page: dict) -> list:
    flags = []
    labels = " | ".join(x["label"] for x in fields_meta)
    if any(x.get("sensitive") or x["type"] == "password" for x in fields_meta):
        flags.append("Asks for a password or secret code. NeuroDesk never fills those; you type them yourself.")
    if re.search(r"card number|cvv|cvc|expiry|iban|bank account|payment", labels, re.I):
        flags.append("Asks for payment or bank details. NeuroDesk does not enter payment details.")
    if re.search(r"passport|national id|cnic|ssn|social security|driver.?s licen[cs]e|tax id", labels, re.I):
        flags.append("Asks for a government ID number. Check it carefully before approving.")
    if re.search(
        r"\bi (declare|certify|attest|confirm|agree|accept)\b|under penalty|legally|binding|terms and conditions|consent",
        labels,
        re.I,
    ):
        flags.append(
            "Contains a declaration or agreement. You will be asked to confirm it again right before submission."
        )
    return flags


def high_impact(s: FormSession) -> bool:
    return any("declaration or agreement" in f or "payment" in f.lower() for f in (_load(s.risk_json, []) or []))


# ---------------------------------------------------------------- session lookup


def active_session(db: Session, conv: Optional[Conversation]) -> Optional[FormSession]:
    if conv is None:
        return None
    return (
        db.query(FormSession)
        .filter(FormSession.conversation_id == conv.id, ~FormSession.workflow_status.in_(list(TERMINAL)))
        .order_by(FormSession.id.desc())
        .first()
    )


def owned(db: Session, user: User, session_id: int) -> FormSession:
    s = db.query(FormSession).filter(FormSession.id == session_id).first()
    if s is None or s.user_id != user.id:
        raise FormError("not_found", "Form session not found.", 404)
    return s


# ---------------------------------------------------------------- the flow


async def _say(db, user, s, text, meta=None, options=None):
    from app.services.email_chat import _say as say

    conv = db.query(Conversation).filter(Conversation.id == s.conversation_id).first()
    return await say(db, user, s.device_id, conv, text, meta={"form_session": s.id, **(meta or {})}, options=options)


async def _dispatch(db, user, s, op, args, label, kind, **purpose):
    from app.services import browser_chat

    conv = db.query(Conversation).filter(Conversation.id == s.conversation_id).first()
    cmd = await browser_chat.dispatch(
        db,
        user,
        s.device_id,
        conv,
        op,
        args,
        label,
        {"kind": kind, "form_session": s.id, **purpose},
        "mobile",
        install_id=s.browser_install_id,
        chained=True,
    )
    return cmd


async def start(
    db: Session, user: User, conv: Conversation, device_id: int, url: str, instructions: str = ""
) -> FormSession:
    if not conv.browser_install_id:
        raise FormError("no_browser", 'Choose a browser first: say "browser automation" and pick a profile.', 409)
    busy = active_session(db, conv)
    if busy is not None and busy.workflow_status not in ("COMPLETED",):
        raise FormError(
            "busy",
            f'A form is already in progress in this chat (form {busy.id}). Finish it or say "cancel the form" first.',
            409,
        )
    s = FormSession(
        user_id=user.id,
        conversation_id=conv.id,
        device_id=conv.browser_device_id or device_id,
        browser_install_id=conv.browser_install_id,
        form_url=(url or "").strip(),
        instructions=instructions[:4000],
        workflow_status="CREATED",
    )
    db.add(s)
    db.commit()
    db.refresh(s)
    await set_status(db, s, "URL_VALIDATION")
    try:
        validate_url(url)
    except FormError as exc:
        await set_status(db, s, "BLOCKED", exc.message)
        raise
    s.domain = urlparse(url).hostname
    await set_status(db, s, "OPENING_FORM")
    cmd = await _dispatch(
        db, user, s, "navigate", {"url": url, "timeout_ms": 45000}, f"Open the form on {s.domain}", "form_open"
    )
    s.task_id = cmd.id
    db.commit()
    return s


async def on_result(db: Session, command: Command, plan: dict, status: str, data: dict) -> bool:
    purpose = plan.get("purpose") or {}
    s = db.query(FormSession).filter(FormSession.id == purpose.get("form_session")).first()
    if s is None:
        return True
    user = db.query(User).filter(User.id == s.user_id).first()
    kind = purpose["kind"]
    if s.workflow_status in TERMINAL:
        return True  # cancelled or finished while a step was running: nothing more is done
    try:
        if kind == "form_open":
            return await _opened(db, user, s, data)
        if kind == "form_schema":
            return await _schema(db, user, s, data, purpose.get("mode", "discover"))
        if kind == "form_fill":
            return await _filled(db, user, s, data, purpose)
        if kind == "form_attach":
            return await _attached(db, user, s, data, purpose)
        if kind == "form_pick":
            return await _picked(db, user, s, data, purpose)
        if kind == "file_find":
            return await _found(db, user, s, data, purpose)
        if kind == "file_check":
            return await _file_checked(db, user, s, data, purpose)
        if kind == "form_nav":
            return await _navigated(db, user, s, data, purpose)
    except FormError as exc:
        await _say(db, user, s, exc.message)
    return True


def _fail_text(data: dict, default: str) -> str:
    code = data.get("code")
    if code == "session_unavailable":
        return 'The browser profile is not connected right now. Open it (the NeuroDesk extension reconnects by itself), then say "retry".'
    return str(data.get("error") or default)[:400]


async def _opened(db, user, s, data):
    if not data.get("ok"):
        await set_status(db, s, "BLOCKED", _fail_text(data, "The form could not be opened."))
        await _say(db, user, s, f"I could not open the form: {_fail_text(data, 'it did not load')}")
        return True
    landed = data.get("url") or s.form_url
    try:
        validate_url(landed)  # every redirect is checked too
    except FormError as exc:
        await set_status(db, s, "BLOCKED", exc.message)
        await _say(
            db,
            user,
            s,
            f"The form address redirected somewhere that is not allowed ({urlparse(landed).hostname}), so I stopped. {exc.message}",
        )
        return True
    s.final_url = landed
    s.domain = urlparse(landed).hostname
    db.commit()
    await set_status(db, s, "DISCOVERING_FIELDS")
    await _dispatch(db, user, s, "form_schema", {}, "Read the form's fields", "form_schema", mode="discover")
    return True


async def _schema(db, user, s, data, mode):
    if not data.get("ok"):
        if mode == "submit_check":
            invalidate_approvals(db, s, "form could not be re-checked")
            await set_status(db, s, "APPROVAL_INVALIDATED", "The form could not be re-checked before submitting.")
            await _say(
                db,
                user,
                s,
                'I could not re-check the form before submitting, so **nothing was submitted**. Say "review" to look at it again.',
            )
            return True
        await set_status(db, s, "BLOCKED", _fail_text(data, "The form could not be read."))
        await _say(db, user, s, f"I could not read the form: {_fail_text(data, 'the page did not answer')}")
        return True
    if mode == "discover":
        return await _discovered(db, user, s, data)
    if mode == "readback":
        return await _readback(db, user, s, data)
    if mode == "page_read":
        return await _page_read(db, user, s, data)
    if mode == "submit_check":
        return await _submit_check(db, user, s, data)
    return True


def _pj(s: FormSession) -> dict:
    return _load(s.page_json, {}) or {}


def _set_pj(db, s: FormSession, d: dict) -> None:
    s.page_json = _j(d)
    db.commit()


def _store_page(s: FormSession, data: dict) -> dict:
    old = _pj(s)
    page = {
        k: data.get(k)
        for k in (
            "has_submit",
            "has_next",
            "has_back",
            "captcha",
            "login",
            "login_wall",
            "closed",
            "submit_label",
            "url",
        )
    }
    for keep in ("walk", "picks", "fix_tries"):  # work in progress that a re-read of the page must not forget
        if old.get(keep):
            page[keep] = old[keep]
    s.page_json = _j(page)
    return page


def current_page(db, s) -> int:
    return max([meta_of(f).get("page", 1) for f in fields_of(db, s) if meta_of(f).get("on_page")] + [1])


def total_pages(db, s) -> int:
    return max([meta_of(f).get("page", 1) for f in fields_of(db, s)] + [1])


async def _discovered(db, user, s, data):
    moved = mode_is_next(s)  # this read follows a click on "Next": the fields are a new page
    page = _store_page(s, data)
    s.form_title = (data.get("title") or s.form_title or "")[:200]
    s.final_url = data.get("url") or s.final_url
    try:
        validate_url(s.final_url)
    except FormError:
        await set_status(db, s, "BLOCKED", "The form moved to a destination that is not allowed.")
        await _say(db, user, s, "The page moved to a destination that is not allowed, so I stopped.")
        return True
    s.domain = urlparse(s.final_url).hostname
    block = None
    if page.get("closed"):
        block = "This form is no longer accepting responses."
    elif page.get("captcha"):
        block = (
            'This form shows a CAPTCHA. NeuroDesk does not solve those. Complete it in the browser, then say "retry".'
        )
    elif page.get("login") or page.get("login_wall"):
        block = 'This form needs you to sign in first. Sign in yourself in the browser (NeuroDesk never types passwords), then say "retry".'
    elif not data.get("fields"):
        block = 'I could not find any form fields on this page. It may be an unsupported kind of form, or it has not finished loading (say "retry").'
    if block:
        await set_status(db, s, "BLOCKED", block)
        await _say(db, user, s, block)
        return True
    s.schema_version = (s.schema_version or 0) + 1
    existing = {f.stable_key: f for f in fields_of(db, s)}
    pos = max([f.position for f in existing.values()] + [0])
    page_no = 1 + max([meta_of(f).get("page", 1) for f in existing.values()] + [0]) if existing and moved else 1
    added = 0
    for raw in (data.get("fields") or [])[:MAX_FIELDS]:
        key = raw["key"]
        meta = {
            k: raw.get(k)
            for k in (
                "options",
                "accept",
                "max_length",
                "pattern",
                "min",
                "max",
                "section",
                "description",
                "placeholder",
                "control",
                "unsupported",
                "sensitive",
                "multiple",
                "disabled",
            )
            if raw.get(k) not in (None, "", [])
        }
        meta["dom_key"], meta["page"], meta["on_page"] = key, page_no, True
        if raw.get("error"):
            meta["page_error"] = raw["error"]
        old = existing.get(key)
        if old is not None and meta_of(old).get("page") == page_no:
            old.label, old.field_type, old.required = raw["label"], raw["type"], bool(raw.get("required"))
            om = meta_of(old)
            old.field_metadata_json = _j({**om, **meta})
            added += 0
            continue
        ukey = key if key not in existing else f"p{page_no}_{key}"
        pos += 1
        f = FormField(
            session_id=s.id,
            stable_key=ukey,
            label=raw["label"] or key,
            field_type=raw["type"],
            required=bool(raw.get("required")),
            field_metadata_json=_j(meta),
            position=pos,
            value_source=None,
            confidence=None,
        )
        existing_val = raw.get("value")
        if existing_val not in (None, "", [], False) and not raw.get("sensitive"):
            f.proposed_value_json = _j(existing_val)
            f.value_source = "existing_form"
        db.add(f)
        existing[ukey] = f
        added += 1
    s.risk_json = _j(
        risk_flags(
            [
                {"label": f.label, "type": f.field_type, "sensitive": meta_of(f).get("sensitive")}
                for f in existing.values()
            ],
            page,
        )
    )
    db.commit()
    await event(user.id, s, "form.fields.detected", count=len(existing), supported_pages=1)
    await set_status(db, s, "MAPPING_FIELDS")
    fields = fields_of(db, s)
    parsed = parse_answers(s.instructions or "", fields)
    _apply(db, s, parsed["values"], "user_message")
    unsupported = [f.label for f in fields if meta_of(f).get("unsupported")]
    saved_note = _use_saved_details(db, user, s, fields)
    llm_note = await _map_with_model(db, user, s)
    if llm_note:
        saved_note = (saved_note + "\n" if saved_note else "") + llm_note
    acct_note = _use_account_details(db, user, s)
    if acct_note:
        saved_note = (saved_note + "\n" if saved_note else "") + acct_note
    unsupported = [f.label for f in fields if meta_of(f).get("unsupported")]
    lines = [
        f"**{s.form_title or 'Form'}** on {s.domain} — {len(fields)} field(s)"
        + (", multi-page (next page after this one)" if page.get("has_next") and not page.get("has_submit") else "")
        + "."
    ]
    flags = _load(s.risk_json, [])
    if flags:
        lines += ["", "⚠️ " + " ".join(flags)]
    if unsupported:
        lines += ["", "These controls cannot be filled by NeuroDesk and need you: " + ", ".join(unsupported) + "."]
    if parsed["_unmatched"]:
        lines += ["", "I did not find a field for: " + ", ".join(parsed["_unmatched"]) + "."]
    if saved_note:
        lines += ["", saved_note]
    await _say(db, user, s, "\n".join(lines))
    await _next_step(db, user, s)
    return True


def _use_account_details(db, user, s) -> str:
    """Name and e-mail of the NeuroDesk account for the empty name / e-mail fields, when no saved detail answered them."""
    mine = {"name": (user.name or "").strip(), "email": (user.email or "").strip()}
    used = []
    for f in fields_of(db, s):
        m = meta_of(f)
        if (
            not m.get("on_page")
            or value_of(f) not in (None, "", [])
            or f.field_type == "file"
            or is_sensitive(f)
            or m.get("unsupported")
            or m.get("disabled")
        ):
            continue
        g = form_vault._group(f.label)
        if g in mine and mine[g] and (g != "name" or _norm(f.label).rstrip(" *") in ("full name", "name", "your name")):
            _apply(db, s, {f.stable_key: (mine[g], "semantic")}, "account_profile")
            used.append(f.label.rstrip(" *"))
    return ("From your NeuroDesk account: " + ", ".join(used) + " (check them in the review).") if used else ""


def _use_saved_details(db, user, s, fields) -> str:
    """Fills empty fields from the user's saved details (non-sensitive, allowed ones) and from a template for this site; says
    what came from where, and offers the sensitive ones instead of using them."""
    note = []
    if not form_vault.items(db, user):
        return ""
    empty = [
        f
        for f in fields
        if value_of(f) in (None, "", [])
        and f.field_type != "file"
        and not is_sensitive(f)
        and not meta_of(f).get("unsupported")
    ]

    def put(f, v, conf):
        _apply(db, s, {f.stable_key: (v, conf)}, "saved_profile")

    tpls = form_vault.templates_for(db, user, s.domain)
    if tpls:
        t = tpls[0]
        saved = {i.item_key: i for i in form_vault.items(db, user)}
        used_t = []
        for mp in json.loads(t.mappings_json or "[]"):
            it = saved.get(mp.get("vault_key") or "")
            f = next(
                (
                    x
                    for x in empty
                    if _norm(x.label).rstrip(" *") == _norm(mp["label"]) and value_of(x) in (None, "", [])
                ),
                None,
            )
            if it is not None and f is not None and not it.sensitive and it.allow_auto_use:
                put(f, it.value, "exact")
                used_t.append(f.label.rstrip(" *"))
        note.append(
            f"Using your template **{t.name}** for this site"
            + (f" ({', '.join(used_t)})" if used_t else "")
            + ". The form is read fresh and you still review and approve it."
        )
        empty = [f for f in empty if value_of(f) in (None, "", [])]
    res = form_vault.apply_saved(db, user, empty, put)
    if res["used"]:
        note.append(
            "From your saved details: "
            + ", ".join(f"{f.label.rstrip(' *')}" for f, _ in res["used"])
            + " (shown as such in the review)."
        )
    if res["offered"]:
        note.append(
            "I have saved details that need your OK before use: "
            + ", ".join(f"{f.label.rstrip(' *')}" for f, _ in res["offered"])
            + ". Say `use saved <detail>` for each one you want filled."
        )
    return "\n".join(note)


async def _map_with_model(db, user, s) -> str:
    """For fields still empty after word-for-word matching, let the model choose among the saved details the user allowed.
    The value written is always the saved one; fields the model is unsure of (< 0.8) are shown in yellow in the review."""
    saved = [i for i in form_vault.items(db, user) if not i.sensitive and i.allow_auto_use]
    empty = [
        f
        for f in fields_of(db, s)
        if meta_of(f).get("on_page")
        and value_of(f) in (None, "", [])
        and f.field_type != "file"
        and not is_sensitive(f)
        and not meta_of(f).get("unsupported")
        and not meta_of(f).get("disabled")
    ]
    if not saved or not empty:
        return ""
    metas = {f.stable_key: meta_of(f) for f in empty}
    hits = await asyncio.to_thread(form_mapper.suggest, empty, metas, saved)
    for f, it, conf in hits:
        _apply(db, s, {f.stable_key: (it.value, form_mapper.confidence_text(conf))}, "saved_profile")
    if not hits:
        return ""
    return (
        "Matched by meaning from your saved details: "
        + ", ".join(f.label.rstrip(" *") for f, _, _ in hits)
        + " (check the yellow ones)."
    )


def mode_is_next(s: FormSession) -> bool:
    return (_load(s.page_json, {}) or {}).get("moved_next") is True


def _apply(db, s, values: dict, source: str) -> list:
    changed = []
    byk = {f.stable_key: f for f in fields_of(db, s)}
    for key, (v, conf) in values.items():
        f = byk.get(key)
        if f is None or is_sensitive(f) or meta_of(f).get("unsupported") or f.field_type == "file":
            continue
        if f.field_type in ("select", "radio", "listbox"):
            fit = _fit_option(f, v)
            v = fit if fit else v
        elif f.field_type in ("checkbox_group", "multiselect"):
            v = [(_fit_option(f, x) or x) for x in (v or [])]
        else:
            v, note = form_values.normalize(f.field_type, f.label, meta_of(f), v)
            if note:
                m = meta_of(f)
                m["normalized"] = note
                f.field_metadata_json = _j(m)
        old = value_of(f)
        f.proposed_value_json = _j(v)
        f.value_source, f.confidence = source, conf
        f.user_reviewed = source == "user_edit"
        f.changed_since_approval = True if old != v else f.changed_since_approval
        changed.append(f.stable_key)
    db.commit()
    return changed


def _missing(db, s) -> tuple:
    """(fields still needing an answer, file fields still needing a file) on the page being worked on."""
    atts = {a.field_key for a in attachments_of(db, s) if a.upload_status != "failed"}
    cur = [f for f in fields_of(db, s) if meta_of(f).get("on_page")]
    need, files = [], []
    for f in cur:
        m = meta_of(f)
        if is_sensitive(f) or m.get("unsupported") or m.get("disabled"):
            continue
        if f.field_type == "file":
            if f.required and f.stable_key not in atts:
                files.append(f)
        elif (
            f.required
            and value_of(f) in (None, "", [])
            and not (f.field_type == "checkbox" and value_of(f) is False and False)
        ):
            need.append(f)
        elif value_of(f) not in (None, "", []) and f.field_type in ("select", "radio", "checkbox_group", "multiselect"):
            v = value_of(f)
            bad = [x for x in (v if isinstance(v, list) else [v]) if not _fit_option(f, x)]
            if bad:
                need.append(f)
    return need, files


async def _next_step(db, user, s):
    need, files = _missing(db, s)
    if need and ONE_BY_ONE:
        await _ask_field(
            db, user, s, need[0], len(need), required=True
        )  # one field at a time, with its choices as buttons
        return
    if need:
        await set_status(db, s, "WAITING_FOR_USER_INPUT")
        lines = ["I still need these (reply like `Label: answer`; I will not guess personal details):"]
        for f in need:
            m = meta_of(f)
            opts = f" — choose: {', '.join(m['options'][:10])}" if m.get("options") else ""
            lines.append(f"- **{f.label.rstrip(' *')}**{' (required)' if f.required else ''}{opts}")
        if files:
            lines.append(
                "\nFiles needed: "
                + ", ".join(f"**{f.label.rstrip(' *')}**" for f in files)
                + " — say `attach C:\\path\\file.pdf to <field>` or send the file in the chat."
            )
        await _say(
            db,
            user,
            s,
            "\n".join(lines),
            meta={
                "kind": "form_input_required",
                "fields": [f.stable_key for f in need],
                "files": [f.stable_key for f in files],
            },
        )
        return
    if files:
        await set_status(db, s, "WAITING_FOR_FILES")
        names = ", ".join(
            f"**{f.label.rstrip(' *')}**" + (f" ({meta_of(f)['accept']})" if meta_of(f).get("accept") else "")
            for f in files
        )
        hint = form_vault.doc_type_for(files[0].label)
        await _say(
            db,
            user,
            s,
            f"I need a file for: {names}. Give the full path of the file on your PC (`attach C:\\Users\\you\\CV.pdf to {files[0].stable_key}`), "
            "or upload it in the chat."
            + (
                f" Or say `find my {hint.replace('_', ' ')}` and I will look in your Documents, Desktop and Downloads."
                if hint
                else ""
            ),
            meta={"kind": "form_attachment_required", "fields": [f.stable_key for f in files]},
        )
        return
    if ASK_OPTIONAL:
        queue = _optional_queue(db, s)
        if queue:
            await _ask_field(db, user, s, queue[0], len(queue))
            return
    await _fill(db, user, s)


async def _fill(db, user, s):
    await set_status(db, s, "FILLING_FORM")
    values, picks = {}, []
    for f in fields_of(db, s):
        m = meta_of(f)
        if not m.get("on_page") or is_sensitive(f) or m.get("unsupported") or f.field_type == "file":
            continue
        v = value_of(f)
        if v in (None, "", []) and f.field_type != "checkbox":
            continue
        if f.value_source == "existing_form" and not f.changed_since_approval:
            continue
        if f.actual_value_json is not None and not f.changed_since_approval:
            continue  # already in the form and unchanged: only new or edited values are written
        if f.field_type == "listbox" or m.get("control") == "aria_list":
            picks.append({"key": m["dom_key"], "value": v, "label": f.label.rstrip(" *")})
        else:
            values[m["dom_key"]] = v
    await event(user.id, s, "form.filling.progress", fields=len(values) + len(picks))
    pj = _pj(s)
    pj["picks"] = picks
    _set_pj(db, s, pj)
    if not values:
        await _after_fill(db, user, s)
        return
    await _dispatch(
        db, user, s, "form_fill", {"values": values}, f"Fill {len(values)} field(s) (not submitting)", "form_fill"
    )


async def _filled(db, user, s, data, purpose):
    if not data.get("ok"):
        await set_status(db, s, "BLOCKED", _fail_text(data, "Filling failed."))
        await _say(db, user, s, f"I could not fill the form: {_fail_text(data, 'the page did not answer')}")
        return True
    byd = {meta_of(f).get("dom_key"): f for f in fields_of(db, s) if meta_of(f).get("on_page")}
    trouble = []
    for dom_key, r in (data.get("results") or {}).items():
        f = byd.get(dom_key)
        if f is None:
            continue
        m = meta_of(f)
        if r.get("ok"):
            f.actual_value_json = _j(r.get("value"))
            m.pop("fill_error", None)
        else:
            m["fill_error"] = r.get("error") or r.get("code")
            trouble.append(f"{f.label.rstrip(' *')}: {m['fill_error']}")
        f.field_metadata_json = _j(m)
        f.changed_since_approval = False
    db.commit()
    if trouble:
        await _say(
            db, user, s, "Some fields could not be filled and need attention:\n" + "\n".join(f"- {t}" for t in trouble)
        )
    await _after_fill(db, user, s)
    return True


async def _after_fill(db, user, s):
    # custom drop-down lists, one at a time (each is opened, then the option is clicked)
    pj = _pj(s)
    if pj.get("picks"):
        nxt = pj["picks"].pop(0)
        _set_pj(db, s, pj)
        await _dispatch(
            db,
            user,
            s,
            "form_pick",
            {"key": nxt["key"], "value": nxt["value"]},
            f'Choose "{nxt["value"]}" in {nxt["label"]}',
            "form_pick",
            dom_key=nxt["key"],
        )
        return
    # files for the fields on this page, one at a time
    for a in attachments_of(db, s):
        if a.upload_status in ("pending", "checked"):
            await _attach(db, user, s, a)
            return
    await set_status(db, s, "VALIDATING_FORM")
    await _dispatch(db, user, s, "form_schema", {}, "Read the form back", "form_schema", mode="readback")


async def _picked(db, user, s, data, purpose):
    f = next(
        (
            x
            for x in fields_of(db, s)
            if meta_of(x).get("dom_key") == purpose.get("dom_key") and meta_of(x).get("on_page")
        ),
        None,
    )
    if f is not None:
        m = meta_of(f)
        if data.get("ok"):
            f.actual_value_json, f.changed_since_approval = _j(data.get("value")), False
            m.pop("fill_error", None)
        else:
            m["fill_error"] = data.get("error") or data.get("code") or "The choice could not be made."
            await _say(db, user, s, f"I could not choose in **{f.label.rstrip(' *')}**: {m['fill_error']}")
        f.field_metadata_json = _j(m)
        db.commit()
    await _after_fill(db, user, s)
    return True


async def _found(db, user, s, data, purpose):
    if not data.get("ok"):
        await _say(db, user, s, f"I could not search for the file: {_fail_text(data, 'the PC did not answer')}")
        return True
    cands = data.get("candidates") or []
    names = {
        "cv": "CV / resume",
        "cover_letter": "cover letter",
        "transcript": "transcript",
        "certificate": "certificate",
    }
    what = names.get(data.get("doc_type"), "document")
    where = ", ".join(data.get("searched") or [])
    if not cands:
        await _say(
            db,
            user,
            s,
            f"I found no {what} by name in {where or 'your Documents, Desktop or Downloads'}. Give the full path: `attach C:\\path\\file.pdf to <field>`.",
        )
        return True
    lines = [
        f"I found {len(cands)} possible {what} file(s) by name in {where} (I only look at file names, never inside the files):"
    ]
    for i, c in enumerate(cands, 1):
        lines.append(f"{i}. **{c['name']}** — {c['size'] // 1024} KB, changed {c['modified']} — `{c['path']}`")
    lines.append("Say the number to attach one (`use 1`), or give another path.")
    await _say(
        db,
        user,
        s,
        "\n".join(lines),
        meta={"kind": "form_file_candidates", "field": purpose.get("field"), "candidates": cands, "done": False},
    )
    return True


async def _attach(db, user, s, a: FormAttachment):
    f = next((x for x in fields_of(db, s) if x.stable_key == a.field_key), None)
    src = (
        {"kind": "pc", "path": a.pc_path}
        if a.source == "pc"
        else {"kind": "chat", "file_id": a.attachment_id, "name": a.original_filename}
    )
    m = meta_of(f) if f else {}
    await _dispatch(
        db,
        user,
        s,
        "form_attach",
        {"key": m.get("dom_key", a.field_key), "sources": [src], "accept": m.get("accept", "")},
        f"Attach {a.original_filename}",
        "form_attach",
        attachment=a.id,
    )


async def _attached(db, user, s, data, purpose):
    a = db.query(FormAttachment).filter(FormAttachment.id == purpose.get("attachment")).first()
    if a is not None:
        if data.get("ok"):
            a.upload_status, a.error = "attached", None
        else:
            a.upload_status, a.error = "failed", _fail_text(data, "The file was not attached.")
            await _say(db, user, s, f"**{a.original_filename}** was not attached: {a.error}")
        db.commit()
    await _after_fill(db, user, s)
    return True


async def _readback(db, user, s, data):
    """Compare what the form now shows with what was proposed; then validate."""
    _store_page(s, data)
    by = {f["key"]: f for f in data.get("fields") or []}
    mism = []
    for f in fields_of(db, s):
        m = meta_of(f)
        raw = by.get(m.get("dom_key"))
        if not m.get("on_page") or raw is None or is_sensitive(f):
            continue
        shown = raw.get("value")
        if f.field_type == "file":
            continue
        f.actual_value_json = _j(shown)
        m["page_error"] = raw.get("error") or None
        if not m["page_error"]:
            m.pop("page_error", None)
        want = value_of(f)
        if want not in (None, "", []) and not _same(want, shown):
            m["mismatch"] = True
            mism.append(f.label.rstrip(" *"))
        else:
            m.pop("mismatch", None)
        f.field_metadata_json = _j(m)
    db.commit()
    result = validate(db, s)
    page = _load(s.page_json, {}) or {}
    walk = page.get("walk")
    if walk and not (page.get("has_next") and not page.get("has_submit") and walk["cur"] < walk["total"]):
        page.pop("walk", None)  # back on the last page: the walk is over
        _set_pj(db, s, page)
        walk = None
    if page.get("has_next") and not page.get("has_submit"):
        if result["problems"]:
            page.pop("walk", None)
            _set_pj(db, s, page)
            await set_status(db, s, "WAITING_FOR_USER_INPUT")
            await _say(
                db,
                user,
                s,
                "This page has problems to fix before moving on: "
                + ", ".join(p.rstrip(" *") for p in result["problems"])
                + ".",
            )
            return True
        if not walk:
            # per-page review: nothing moves on until the user has seen this page's answers and confirmed them
            await _page_review(db, user, s, mism)
            return True
        await _dispatch(
            db, user, s, "form_nav", {"which": "next"}, "Go to the next page of the form", "form_nav", which="next"
        )
        return True
    if mism:
        await _say(
            db,
            user,
            s,
            "The form shows different values than I entered for: "
            + ", ".join(mism)
            + ". They are marked in the review.",
        )
    await _review(db, user, s)
    return True


async def _page_review(db, user, s, mism=None):
    """Shows this page's answers and waits for the user to confirm the page before the form's Next button is pressed."""
    await set_status(db, s, "WAITING_FOR_PAGE_CONFIRMATION")
    cur, total = current_page(db, s), total_pages(db, s)
    rows = []
    for f in fields_of(db, s):
        m = meta_of(f)
        if not m.get("on_page") or m.get("unsupported"):
            continue
        rows.append(
            {
                "key": f.stable_key,
                "label": f.label.rstrip(" *"),
                "display": display_value(f),
                "required": bool(f.required),
                "validation": f.validation_status,
            }
        )
    lines = [f"**Page {cur} review** — {s.form_title or 'Form'} ({s.domain})", ""]
    for r in rows:
        lines.append(f"- **{r['label']}**{' *' if r['required'] else ''}: {r['display']}")
    for a in attachments_of(db, s):
        if a.upload_status not in ("failed", "rejected"):
            lines.append(f"- 📎 **{a.field_key}**: {a.original_filename}")
    if mism:
        lines.append("\n⚠️ The form shows different values than I entered for: " + ", ".join(mism) + ".")
    lines += [
        "",
        "Nothing has moved on yet and nothing is submitted. Say `set <field> to <value>` to change an answer, **`confirm page`** to continue to the next page, or `cancel the form`.",
    ]
    await _say(
        db,
        user,
        s,
        "\n".join(lines),
        meta={
            "kind": "form_page_review",
            "page": cur,
            "total_known": total,
            "draft_version": s.draft_version,
            "fields": rows,
        },
        options=[f"Confirm page {cur}", "Cancel the form"],
    )


async def confirm_page(db: Session, user: User, s: FormSession) -> None:
    """The user confirmed the current page: only now is the form's Next button pressed (and the answers of this page are final for that click)."""
    if s.workflow_status != "WAITING_FOR_PAGE_CONFIRMATION":
        raise FormError("not_waiting", "There is no page waiting for confirmation.", 409)
    blocking = validate(db, s)["problems"]
    if blocking:
        raise FormError(
            "page_invalid", "This page still has problems: " + ", ".join(p.rstrip(" *") for p in blocking) + ".", 409
        )
    await set_status(db, s, "NAVIGATING_NEXT_PAGE")
    page = _pj(s)
    page["moved_next"] = True
    _set_pj(db, s, page)
    for f in fields_of(db, s):
        m = meta_of(f)
        m["on_page"] = False
        f.field_metadata_json = _j(m)
    db.commit()
    await event(s.user_id, s, "form.page.validated", page=current_page(db, s))
    await _dispatch(
        db, user, s, "form_nav", {"which": "next"}, "Go to the next page of the form", "form_nav", which="next"
    )


async def _page_read(db, user, s, data):
    """A page reached while walking back to an earlier page (to edit it) and forward again to the last one."""
    page = _store_page(s, data)
    walk = page.get("walk")
    if not walk:
        return await _readback(db, user, s, data)
    cur = walk["cur"]
    by = {f["key"]: f for f in data.get("fields") or []}
    for f in fields_of(db, s):
        m = meta_of(f)
        m["on_page"] = m.get("page", 1) == cur
        raw = by.get(m.get("dom_key"))
        if m["on_page"] and raw is not None and f.field_type != "file" and not is_sensitive(f):
            f.actual_value_json = _j(raw.get("value"))
            want = value_of(f)
            if want not in (None, "", []) and not _same(want, raw.get("value")):
                m["mismatch"] = True
            else:
                m.pop("mismatch", None)
        f.field_metadata_json = _j(m)
    db.commit()
    if walk["dir"] == "back":
        if cur > walk["target"]:
            await _dispatch(db, user, s, "form_nav", {"which": "back"}, "Go back a page", "form_nav", which="back")
            return True
        walk["dir"] = "fwd"
        page["walk"] = walk
        _set_pj(db, s, page)
        await _fill(db, user, s)  # writes the changed values on this page, then reads back and moves forward again
        return True
    if cur < walk["total"] and page.get("has_next"):
        await _dispatch(db, user, s, "form_nav", {"which": "next"}, "Go to the next page", "form_nav", which="next")
        return True
    page.pop("walk", None)
    _set_pj(db, s, page)
    return await _readback(db, user, s, data)


def _same(a, b) -> bool:
    def n(x):
        if isinstance(x, list):
            return sorted(_norm(str(i)) for i in x)
        if isinstance(x, bool):
            return x
        return _norm(str(x))

    return n(a) == n(b)


async def _navigated(db, user, s, data, purpose):
    which = purpose.get("which")
    pj = _pj(s)
    walk = pj.get("walk")
    if which in ("next", "back") and walk:
        if not data.get("ok"):
            pj.pop("walk", None)
            _set_pj(db, s, pj)
            await set_status(db, s, "VALIDATION_FAILED", "Could not move between the form's pages.")
            await _say(
                db,
                user,
                s,
                f"I could not move {'back' if which == 'back' else 'forward'} between the form's pages ({_fail_text(data, 'the button did not work')}). "
                'Your change is saved here, but the form on the page may still show the old value: fix it in the browser, then say "revalidate".',
            )
            return True
        walk["cur"] += -1 if which == "back" else 1
        pj["walk"] = walk
        _set_pj(db, s, pj)
        await _dispatch(db, user, s, "form_schema", {}, "Read the page", "form_schema", mode="page_read")
        return True
    if which == "next":
        if not data.get("ok"):
            await set_status(db, s, "BLOCKED", _fail_text(data, "Could not go to the next page."))
            await _say(db, user, s, f"I could not go to the next page: {_fail_text(data, 'the button did not work')}")
            return True
        await set_status(db, s, "DISCOVERING_FIELDS")
        await _dispatch(db, user, s, "form_schema", {}, "Read the next page", "form_schema", mode="discover")
        return True
    if which == "back":
        return True
    if which in ("submit", "check"):
        return await _submitted(db, user, s, data)
    return True


# ---------------------------------------------------------------- review


def _low_confidence(f: FormField) -> bool:
    """A filled value the user has not looked at yet and the mapping was not sure of (shown in yellow in the review)."""
    sc = form_values.score(f.confidence)
    return (
        sc is not None and sc < form_values.LOW_CONFIDENCE and not f.user_reviewed and value_of(f) not in (None, "", [])
    )


def review(db: Session, s: FormSession) -> dict:
    fields = []
    for f in fields_of(db, s):
        m = meta_of(f)
        fields.append(
            {
                "key": f.stable_key,
                "label": f.label.rstrip(" *"),
                "type": f.field_type,
                "required": bool(f.required),
                "value": None if is_sensitive(f) else value_of(f),
                "display": display_value(f),
                "actual": None if is_sensitive(f) else _load(f.actual_value_json),
                "source": f.value_source,
                "confidence": f.confidence,
                "confidence_score": form_values.score(f.confidence),
                "normalized": m.get("normalized"),
                "low_confidence": _low_confidence(f),
                "validation": f.validation_status,
                "why": m.get("why") or m.get("fill_error"),
                "options": m.get("options"),
                "section": m.get("section"),
                "page": m.get("page", 1),
                "mismatch": bool(m.get("mismatch")),
                "reviewed": bool(f.user_reviewed),
                "changed_since_approval": bool(f.changed_since_approval),
                "unsupported": m.get("unsupported"),
                "sensitive": is_sensitive(f),
            }
        )
    atts = [
        {
            "id": a.id,
            "field": a.field_key,
            "name": a.original_filename,
            "size": a.file_size,
            "source": a.source,
            "status": a.upload_status,
            "error": a.error,
            "mime": a.detected_mime_type,
        }
        for a in attachments_of(db, s)
    ]
    blocking = [f["label"] for f in fields if f["validation"] == "invalid"] + [
        f["label"] for f in fields if f["mismatch"]
    ]
    return {
        "session_id": s.id,
        "status": s.workflow_status,
        "title": s.form_title,
        "domain": s.domain,
        "url": s.final_url or s.form_url,
        "draft_version": s.draft_version,
        "draft_hash": draft_hash(db, s),
        "fields": fields,
        "attachments": atts,
        "risk": _load(s.risk_json, []),
        "manual_fields": [f["label"] for f in fields if f["validation"] == "manual"],
        "blocking": blocking,
        "can_approve": not blocking
        and s.workflow_status in ("READY_FOR_REVIEW", "WAITING_FOR_APPROVAL", "APPROVAL_INVALIDATED"),
        "needs_final_confirmation": high_impact(s),
        "approved": bool(s.approved_draft_hash),
    }


async def _review(db, user, s):
    if s.workflow_status != "READY_FOR_REVIEW":
        await set_status(db, s, "READY_FOR_REVIEW")
    r = review(db, s)
    lines = [f"**Review before submitting** — {r['title'] or 'Form'} ({r['domain']}), draft {r['draft_version']}", ""]
    for f in r["fields"]:
        icon = {"valid": "✓", "invalid": "✗", "manual": "✋", "unknown": "•"}.get(f["validation"], "•")
        lines.append(
            f"{icon} **{f['label']}**{' *' if f['required'] else ''}: {f['display']}"
            + ("  _(from your saved details)_" if f["source"] == "saved_profile" else "")
            + ("  🟡 _not sure this is the right detail, please check_" if f["low_confidence"] else "")
            + (f"  _({f['normalized']})_" if f.get("normalized") else "")
            + (f"  _{f['why']}_" if f["why"] else "")
            + ("  ⚠️ the form shows a different value" if f["mismatch"] else "")
        )
    for a in r["attachments"]:
        lines.append(
            f"📎 **{a['field']}**: {a['name']} ({(a['size'] or 0) // 1024} KB, {'from your PC' if a['source'] == 'pc' else 'from the chat'}) — {a['status']}"
            + (f" — {a['error']}" if a["error"] else "")
        )
    if r["manual_fields"]:
        lines += ["", "✋ You need to do these yourself in the browser: " + ", ".join(r["manual_fields"]) + "."]
    if r["risk"]:
        lines += ["", "⚠️ " + " ".join(r["risk"])]
    lines += [
        "",
        ("Fix these first: " + ", ".join(r["blocking"]) + ". Say `set <field> to <value>`.")
        if r["blocking"]
        else "Say `set <field> to <value>` to change something, `attach <path> to <field>` to add or replace a file, or **`approve`** to approve exactly this draft. "
        "**Approving will submit the form.**",
    ]
    await _say(
        db,
        user,
        s,
        "\n".join(lines),
        meta={
            "kind": "form_review",
            "draft_version": r["draft_version"],
            "draft_hash": r["draft_hash"],
            "can_approve": r["can_approve"],
            "fields": [
                {k: f[k] for k in ("key", "label", "display", "validation", "required", "low_confidence")}
                for f in r["fields"]
            ],
        },
    )


# ---------------------------------------------------------------- user actions (chat and API both call these)


async def set_field(db: Session, user: User, s: FormSession, key: str, value, source: str = "user_edit") -> FormField:
    if s.workflow_status not in _EDITABLE:
        raise FormError(
            "not_editable", f"The form cannot be edited while it is {s.workflow_status.lower().replace('_', ' ')}.", 409
        )
    f = next((x for x in fields_of(db, s) if x.stable_key == key), None)
    if f is None:
        raise FormError("not_found", "No such field in this form.", 404)
    if is_sensitive(f) or meta_of(f).get("unsupported") or f.field_type == "file":
        raise FormError(
            "not_editable",
            "NeuroDesk does not fill this field; "
            + ("use the attach command for files." if f.field_type == "file" else "enter it yourself in the browser."),
            409,
        )
    pg, cur = meta_of(f).get("page", 1), current_page(db, s)
    _apply(db, s, {key: (_coerce(f, value) if isinstance(value, str) else value, "exact")}, source)
    await bump_draft(db, s, f"field {f.label[:40]} changed")
    if pg < cur or (not meta_of(f).get("on_page") and pg != cur):
        # an earlier page of a multi-page form: go back to it, write the value, and come forward again
        if s.workflow_status != "FILLING_FORM":
            await set_status(db, s, "FILLING_FORM")
        pj = _pj(s)
        pj["walk"] = {"target": pg, "cur": cur, "total": total_pages(db, s), "dir": "back"}
        _set_pj(db, s, pj)
        await _say(db, user, s, f"Going back to page {pg} to change **{f.label.rstrip(' *')}**, then forward again.")
        await _dispatch(db, user, s, "form_nav", {"which": "back"}, f"Go back to page {pg}", "form_nav", which="back")
        return f
    if s.workflow_status in (
        "READY_FOR_REVIEW",
        "WAITING_FOR_APPROVAL",
        "APPROVAL_INVALIDATED",
        "VALIDATION_FAILED",
        "WAITING_FOR_PAGE_CONFIRMATION",
    ):
        await set_status(db, s, "FILLING_FORM") if "FILLING_FORM" in TRANSITIONS[s.workflow_status] else None
        await _fill(db, user, s) if s.workflow_status == "FILLING_FORM" else None
    elif s.workflow_status in ("WAITING_FOR_USER_INPUT", "WAITING_FOR_FILES", "MAPPING_FIELDS"):
        await _next_step(db, user, s)
    return f


async def add_attachment(
    db: Session,
    user: User,
    s: FormSession,
    field_key: str,
    source: str,
    path: Optional[str] = None,
    file_id: Optional[str] = None,
) -> FormAttachment:
    if s.workflow_status not in _EDITABLE:
        raise FormError("not_editable", "Files cannot be added in this state.", 409)
    f = next((x for x in fields_of(db, s) if x.stable_key == field_key), None)
    if f is None or f.field_type != "file":
        raise FormError("not_found", "That is not a file upload field of this form.", 404)
    if source not in ("pc", "chat"):
        raise FormError("bad_source", "A file comes from the PC or from the chat.")
    if len(attachments_of(db, s)) >= MAX_FILES_PER_FORM and not any(
        a.field_key == field_key for a in attachments_of(db, s)
    ):
        raise FormError("too_many", f"At most {MAX_FILES_PER_FORM} files can be attached to a form.")
    if source == "pc":
        p = (path or "").strip().strip("\"'")
        if not re.match(r"^[A-Za-z]:\\", p) or ".." in p.replace("/", "\\").split("\\"):
            raise FormError("bad_path", "Give the file's full path on your PC, like C:\\Users\\you\\Documents\\CV.pdf.")
        name = p.replace("/", "\\").split("\\")[-1]
        row = FormAttachment(
            session_id=s.id,
            field_key=field_key,
            source="pc",
            pc_path=p,
            original_filename=name[:200],
            upload_status="pending",
        )
    else:
        att = db.query(Attachment).filter(Attachment.id == (file_id or "")).first()
        if att is None or att.user_id != user.id:
            raise FormError("not_found", "That chat file was not found.", 404)
        row = FormAttachment(
            session_id=s.id,
            field_key=field_key,
            source="chat",
            attachment_id=att.id,
            original_filename=att.name,
            file_size=att.size,
            upload_status="checked",
        )
    for old in attachments_of(db, s):  # one file per field unless the field takes several: a new one replaces the old
        if old.field_key == field_key and not meta_of(f).get("multiple"):
            db.delete(old)
    db.add(row)
    db.commit()
    db.refresh(row)
    await bump_draft(db, s, f"file for {f.label[:40]} changed")
    if source == "pc":  # the PC checks it exists, is readable and an allowed type and size; nothing is attached yet
        await _dispatch(
            db,
            user,
            s,
            "file_check",
            {"path": row.pc_path},
            f"Check {row.original_filename} on your PC",
            "file_check",
            attachment=row.id,
        )
    else:
        await _after_file_known(db, user, s)
    return row


async def _file_checked(db, user, s, data, purpose):
    a = db.query(FormAttachment).filter(FormAttachment.id == purpose.get("attachment")).first()
    if a is None:
        return True
    if not data.get("ok"):
        a.upload_status, a.error = "failed", _fail_text(data, "The file cannot be used.")
        db.commit()
        await _say(
            db,
            user,
            s,
            f"I cannot use **{a.original_filename}**: {a.error} Send another file (`attach <path> to {a.field_key}`).",
        )
        return True
    a.file_size, a.detected_mime_type, a.upload_status, a.error = data.get("size"), data.get("mime"), "checked", None
    a.original_filename = data.get("name") or a.original_filename
    db.commit()
    await _say(
        db,
        user,
        s,
        f"Found **{a.original_filename}** on your PC ({(a.file_size or 0) // 1024} KB) for the field **{a.field_key}**.",
    )
    await _after_file_known(db, user, s)
    return True


async def _after_file_known(db, user, s):
    if s.workflow_status in ("WAITING_FOR_USER_INPUT", "WAITING_FOR_FILES", "MAPPING_FIELDS"):
        await _next_step(db, user, s)
    elif s.workflow_status in (
        "READY_FOR_REVIEW",
        "WAITING_FOR_APPROVAL",
        "APPROVAL_INVALIDATED",
        "VALIDATION_FAILED",
        "WAITING_FOR_PAGE_CONFIRMATION",
    ):
        await set_status(db, s, "FILLING_FORM")
        await _after_fill(db, user, s)


async def revalidate(db: Session, user: User, s: FormSession) -> None:
    if s.workflow_status not in _EDITABLE:
        raise FormError("not_editable", "The form cannot be re-checked in this state.", 409)
    await set_status(db, s, "VALIDATING_FORM") if "VALIDATING_FORM" in TRANSITIONS[s.workflow_status] else None
    await _dispatch(db, user, s, "form_schema", {}, "Read the form back", "form_schema", mode="readback")


async def approve(
    db: Session, user: User, s: FormSession, draft_version: int, final_confirm: bool = False
) -> FormApproval:
    """Approval of exactly this draft. The backend recomputes the hash; a changed draft cannot be approved by an old version number."""
    if s.workflow_status not in ("READY_FOR_REVIEW", "WAITING_FOR_APPROVAL", "APPROVAL_INVALIDATED"):
        raise FormError(
            "not_ready",
            f"The form is {s.workflow_status.lower().replace('_', ' ')}, so there is nothing to approve.",
            409,
        )
    if draft_version != s.draft_version:
        raise FormError(
            "stale_draft",
            f"You reviewed draft {draft_version}, but the form is now at draft {s.draft_version}. Review it again.",
            409,
        )
    r = review(db, s)
    if r["blocking"]:
        raise FormError("not_valid", "Fix these first: " + ", ".join(r["blocking"]), 409)
    if high_impact(s) and not final_confirm:
        raise FormError(
            "final_confirmation_required",
            "This form contains a declaration or agreement. Confirm it explicitly (final_confirm) to approve.",
            409,
        )
    invalidate_approvals(db, s, "replaced by a new approval")
    h = draft_hash(db, s)
    ap = FormApproval(
        session_id=s.id,
        user_id=user.id,
        draft_version=s.draft_version,
        approved_draft_hash=h,
        final_confirmation=bool(final_confirm),
        expires_at=datetime.utcnow() + timedelta(minutes=APPROVAL_MINUTES),
    )
    s.approved_draft_hash, s.approval_timestamp = h, datetime.utcnow()
    db.add(ap)
    db.commit()
    db.refresh(ap)
    await set_status(db, s, "WAITING_FOR_APPROVAL")
    await event(user.id, s, "form.approval.received")
    return ap


def _check_approval(db: Session, s: FormSession) -> FormApproval:
    ap = (
        db.query(FormApproval)
        .filter(FormApproval.session_id == s.id, FormApproval.approval_status == "active")
        .order_by(FormApproval.id.desc())
        .first()
    )
    if ap is None or not s.approved_draft_hash:
        raise FormError(
            "not_approved",
            "This draft has not been approved (or its approval was cancelled by a change). Review it and approve it first.",
            409,
        )
    if ap.expires_at and ap.expires_at < datetime.utcnow():
        ap.approval_status = "expired"
        db.commit()
        raise FormError("approval_expired", "The approval expired. Review the draft and approve it again.", 409)
    if ap.draft_version != s.draft_version or ap.approved_draft_hash != draft_hash(db, s):
        ap.approval_status, ap.invalidated_at, ap.invalidated_reason = "invalidated", datetime.utcnow(), "draft changed"
        db.commit()
        raise FormError(
            "draft_changed", "The draft changed after it was approved. Review it and approve it again.", 409
        )
    if high_impact(s) and not ap.final_confirmation:
        raise FormError(
            "final_confirmation_required",
            "This form needs your explicit final confirmation before it is submitted.",
            409,
        )
    return ap


async def submit(db: Session, user: User, s: FormSession) -> None:
    if s.workflow_status in ("SUBMITTING", "VERIFYING_SUBMISSION", "COMPLETED", "RESULT_UNKNOWN"):
        raise FormError(
            "already_submitted",
            {
                "COMPLETED": "This form was already submitted.",
                "RESULT_UNKNOWN": "A submission was sent and its result is unknown. "
                "Check the result first; submitting again could send it twice.",
            }.get(s.workflow_status, "The form is already being submitted."),
            409,
        )
    if s.workflow_status != "WAITING_FOR_APPROVAL":
        raise FormError("not_approved", "The form has not been approved yet.", 409)
    ap = _check_approval(db, s)
    ap.approval_status = "used"  # one-time: a second call finds no active approval
    db.commit()
    await set_status(db, s, "SUBMITTING")
    await _dispatch(
        db, user, s, "form_schema", {}, "Check the form once more before submitting", "form_schema", mode="submit_check"
    )


async def _submit_check(db, user, s, data):
    """The last look before the click: same domain, same form, same values as the approved draft."""
    problems = []
    try:
        if urlparse(data.get("url") or "").hostname != s.domain:
            problems.append("the page is on a different website now")
        validate_url(data.get("url") or "")
    except FormError:
        problems.append("the page is on a destination that is not allowed")
    by = {f["key"]: f for f in data.get("fields") or []}
    for f in fields_of(db, s):
        m = meta_of(f)
        if not m.get("on_page") or is_sensitive(f) or f.field_type == "file":
            continue
        raw = by.get(m.get("dom_key"))
        if raw is None:
            problems.append(f'the field "{f.label.rstrip(" *")}" is no longer on the page')
        elif value_of(f) not in (None, "", []) and not _same(value_of(f), raw.get("value")):
            problems.append(f'"{f.label.rstrip(" *")}" was changed on the page')
    page = _store_page(s, data)
    if page.get("captcha") or page.get("login"):
        problems.append("the page now asks for a CAPTCHA or sign-in")
    if not page.get("has_submit"):
        problems.append("the submit button is not on the page")
    if problems:
        invalidate_approvals(db, s, "form changed before submit")
        await set_status(db, s, "APPROVAL_INVALIDATED", "; ".join(problems)[:400])
        await event(user.id, s, "form.approval.invalidated", reason="form changed")
        await _say(
            db,
            user,
            s,
            "**Nothing was submitted.** Before sending, I found that "
            + "; ".join(problems)
            + '. The approval no longer applies. Say "review" to look at the form again.',
        )
        return True
    await _dispatch(
        db, user, s, "form_nav", {"which": "submit"}, "Submit the approved form", "form_nav", which="submit"
    )
    return True


async def _submitted(db, user, s, data):
    s.submitted_timestamp = datetime.utcnow()
    db.commit()
    if s.workflow_status == "SUBMITTING":
        await set_status(db, s, "VERIFYING_SUBMISSION")
    if not data.get("ok"):
        # the click may or may not have gone through: do not retry
        await set_status(db, s, "RESULT_UNKNOWN", _fail_text(data, "No answer after submitting."))
        await _say(
            db,
            user,
            s,
            f"I clicked submit but did not get a clear answer ({_fail_text(data, 'no response')}). **It may have been sent**, so I will not send it again. "
            'Say "check the result" to look at the page for a confirmation.',
        )
        return True
    s.final_url = data.get("url") or s.final_url
    if data.get("captcha"):
        await set_status(db, s, "BLOCKED", "CAPTCHA after submit")
        await _say(
            db,
            user,
            s,
            'The site is asking for a CAPTCHA / human check. NeuroDesk does not solve those. Complete it in the browser; then say "check the result".',
        )
        return True
    if data.get("confirmed"):
        s.confirmation_reference = data.get("reference")
        db.commit()
        await set_status(db, s, "COMPLETED")
        await _say(
            db,
            user,
            s,
            "✅ **Submitted and confirmed.** The page says the response was received"
            + (f" — reference **{data['reference']}**" if data.get("reference") else "")
            + f".\n\n- Form: {s.form_title or 'Form'} ({s.domain})\n- Time: {s.submitted_timestamp:%Y-%m-%d %H:%M} UTC\n- Final page: {s.final_url}",
            meta={"kind": "form_result", "status": "COMPLETED", "reference": data.get("reference")},
        )
        return True
    if data.get("errors") or data.get("still_has_submit"):
        errs = data.get("errors") or []
        shown = "The website did **not** accept the form" + (
            ": " + "; ".join(errs[:5]) if errs else " (it is still showing the form)"
        )
        pj = _pj(s)
        tries = int(pj.get("fix_tries") or 0)
        if tries < MAX_FIX_TRIES:
            # read the form again so the fields the site flagged are marked, then back to review: the old approval is spent,
            # so nothing is sent again until the user approves the corrected draft
            pj["fix_tries"] = tries + 1
            _set_pj(db, s, pj)
            await set_status(db, s, "VALIDATION_FAILED", "; ".join(errs)[:400] or "The form is still showing")
            await _say(
                db,
                user,
                s,
                shown + f". I am checking which fields it flagged (attempt {tries + 1} of {MAX_FIX_TRIES}).",
                meta={"kind": "form_result", "status": "VALIDATION_FAILED"},
            )
            await set_status(db, s, "VALIDATING_FORM")
            await _dispatch(
                db,
                user,
                s,
                "form_schema",
                {},
                "Read the form back after the site's errors",
                "form_schema",
                mode="readback",
            )
            return True
        await set_status(db, s, "VALIDATION_FAILED", "; ".join(errs)[:400] or "The form is still showing")
        await _say(
            db,
            user,
            s,
            shown
            + f". I tried {MAX_FIX_TRIES} times and stopped. Fix the fields yourself (`set <field> to <value>`), then review and approve again.",
            meta={"kind": "form_result", "status": "VALIDATION_FAILED"},
        )
        return True
    await set_status(db, s, "RESULT_UNKNOWN", "No confirmation found")
    await _say(
        db,
        user,
        s,
        "I clicked submit, but the page shows no clear confirmation or error. **It may have been sent**, so I will not send it again. "
        'Check your email or the site, or say "check the result" to look at the page again.',
        meta={"kind": "form_result", "status": "RESULT_UNKNOWN"},
    )
    return True


async def check_result(db: Session, user: User, s: FormSession) -> None:
    if s.workflow_status not in ("RESULT_UNKNOWN", "VERIFYING_SUBMISSION", "SUBMITTING"):
        raise FormError("not_applicable", "There is no submission to check.", 409)
    await _dispatch(db, user, s, "form_result", {}, "Look for the submission result", "form_nav", which="check")


async def cancel(db: Session, user: User, s: FormSession) -> None:
    if s.workflow_status in TERMINAL:
        return
    invalidate_approvals(db, s, "cancelled")
    if s.workflow_status in ("SUBMITTING", "VERIFYING_SUBMISSION"):
        s.status_reason = "Cancelled while submitting; the form may already have been sent."
    await set_status(db, s, "CANCELLED", s.status_reason or "Cancelled by the user")


async def retry(db: Session, user: User, s: FormSession) -> None:
    """Read the form again (after the user signed in or solved a CAPTCHA themselves)."""
    if s.workflow_status == "BLOCKED":
        s.workflow_status = "DISCOVERING_FIELDS"  # a blocked page may be retried once the user fixed the cause
        db.commit()
        await _dispatch(db, user, s, "form_schema", {}, "Read the form's fields", "form_schema", mode="discover")
    elif s.workflow_status in _EDITABLE:
        await revalidate(db, user, s)


# ---------------------------------------------------------------- the chat

_URL = re.compile(r"https?://[^\s<>\"']+")
START = re.compile(
    r"^\s*(?:please\s+)?(?:open|fill|complete|apply|register|submit|go\s+to)\b.*\b(?:form|application|survey|registration|questionnaire)\b|^\s*fill\s+(?:in|out)\b",
    re.I,
)
APPROVE = re.compile(
    r"^\s*(?:i\s+)?(?:approve|approved)(?:\s+(?:it|this|the\s+draft|and\s+submit))?\s*[.!]*$|^\s*yes[,.]?\s*(?:approve|submit)(?:\s+it)?\s*[.!]*$",
    re.I,
)
PAGE_CONFIRM = re.compile(
    r"^\s*(?:yes[,.]?\s*)?(?:confirm(?:\s+page(?:\s+\d+)?)?|next(?:\s+page)?|go\s+to\s+the\s+next\s+page|continue(?:\s+to\s+the\s+next\s+page)?|looks?\s+good|ok(?:ay)?|yes)\s*[.!]*\s*$",
    re.I,
)
CONFIRM_FINAL = re.compile(
    r"^\s*(?:yes[,.]?\s*)?i\s+confirm(?:\s+(?:the\s+)?(?:declaration|it|everything))?\s*[.!]*$", re.I
)
SUBMIT_NOW = re.compile(r"^\s*submit(?:\s+(?:it|the\s+form|now))?\s*[.!]*$", re.I)
CANCEL = re.compile(
    r"^\s*(?:cancel|stop|abort|discard)\s+(?:the\s+)?(?:form|application|this)\b.*$|^\s*cancel\s*[.!]*$", re.I
)
REVIEW = re.compile(
    r"^\s*(?:show\s+(?:me\s+)?(?:the\s+)?)?(?:review|draft|summary)(?:\s+(?:the\s+)?(?:form|draft))?\s*[.!?]*$|^\s*(?:what|show).*\b(?:filled|entered)\b",
    re.I,
)
REVALIDATE = re.compile(r"^\s*(?:re-?validate|check\s+(?:the\s+)?form|re-?check)\s*[.!]*$", re.I)
RETRY = re.compile(
    r"^\s*(?:retry|try\s+again|continue|i(?:'ve|\s+have)\s+(?:signed\s+in|logged\s+in|solved\s+it|done\s+it))\b.*$",
    re.I,
)
CHECK_RESULT = re.compile(
    r"^\s*(?:check|look\s+at|what(?:'s|\s+is))\s+(?:the\s+)?(?:result|submission|status)\b.*$", re.I
)
SET = re.compile(
    r"^\s*(?:set|change|edit|update|make)\s+(?:the\s+)?(?P<label>.+?)\s+(?:to|as|=)\s+(?P<value>.+?)\s*$", re.I
)
ATTACH = re.compile(
    r"^\s*(?:attach|upload|use)\s+[\"']?(?P<path>[A-Za-z]:\\[^\"'\n]+?)[\"']?(?:\s+(?:to|for|as|in)\s+(?:the\s+)?(?P<field>.+?))?\s*[.!]*$",
    re.I,
)
ATTACH_CHAT = re.compile(
    r"^\s*(?:attach|upload|use)\s+(?:the\s+)?(?:chat\s+)?file\s+(?P<id>[0-9a-f-]{36})(?:\s+(?:to|for|as|in)\s+(?:the\s+)?(?P<field>.+?))?\s*[.!]*$",
    re.I,
)


SAVE_FOR_FORMS = re.compile(
    r"^\s*(?:save|remember)\s+(?:for|in)\s+(?:my\s+)?(?:future\s+)?forms?\s*[:,-]?\s*(?P<label>[^:=\n]{2,60}?)\s*[:=]\s*(?P<value>.+?)\s*$",
    re.I,
)
SHOW_SAVED = re.compile(r"^\s*(?:show|list|what)\b.*\bsaved\s+form\s+(?:details|info|information|data)\b", re.I)
FORGET_SAVED = re.compile(
    r"^\s*(?:forget|delete|remove)\s+(?:my\s+)?saved\s+(?:form\s+)?(?:detail\s+)?(?P<label>.+?)\s*[.!]*$", re.I
)
SAVE_DETAILS = re.compile(
    r"^\s*save\s+(?:my\s+|these\s+)?(?:form\s+)?details(?:\s+for\s+(?:future\s+)?forms?)?\s*[.!]*$", re.I
)
USE_SAVED = re.compile(r"^\s*use\s+(?:my\s+)?saved\s+(?P<label>.+?)\s*[.!]*$", re.I)
TEMPLATE_SAVE = re.compile(
    r"^\s*save\s+this\s+form\s+as\s+(?:a\s+)?template(?:\s+(?:called|named)?\s*(?P<name>.+?))?\s*[.!]*$", re.I
)
TEMPLATE_LIST = re.compile(r"^\s*(?:show|list)\s+(?:my\s+)?form\s+templates\s*[.!?]*$", re.I)
TEMPLATE_DELETE = re.compile(
    r"^\s*(?:delete|remove|forget)\s+(?:the\s+)?form\s+template\s+(?P<name>.+?)\s*[.!]*$", re.I
)
FIND_DOC = re.compile(
    r"^\s*(?:find|search\s+for|look\s+for|locate)\s+(?:my\s+)?(?P<doc>cv|resume|r[eé]sum[eé]|cover\s+letter|transcript|certificates?|diploma)(?:\s+(?:for|in|to)\s+(?:the\s+)?(?P<field>.+?))?\s*[.!?]*$",
    re.I,
)
PICK = re.compile(r"^\s*(?:use|take|attach|choose)?\s*(?:number\s+|no\.?\s*|#)?(?P<n>\d{1,2})\s*[.!]*$", re.I)
_DOC_KEY = {
    "cv": "cv",
    "resume": "cv",
    "résumé": "cv",
    "resumé": "cv",
    "résume": "cv",
    "cover letter": "cover_letter",
    "transcript": "transcript",
    "certificate": "certificate",
    "certificates": "certificate",
    "diploma": "certificate",
}


async def _say_conv(db, user, device_id, conv, text, meta=None):
    from app.services.email_chat import _say as say

    return await say(db, user, device_id, conv, text, meta=meta)


async def _vault_chat(db, user, device_id, text, conv, s):
    """Saved details and templates: they work with or without a form in progress."""
    m = SAVE_FOR_FORMS.match(text)
    if m:
        try:
            it = form_vault.upsert(db, user, m.group("label"), m.group("value"), "user")
        except ValueError as exc:
            return await _say_conv(db, user, device_id, conv, str(exc))
        extra = (
            " It looks sensitive, so I will only use it when you say `use saved " + it.label.lower() + "`."
            if it.sensitive
            else " I will fill it into forms that ask for it, and show where it came from."
        )
        return await _say_conv(
            db,
            user,
            device_id,
            conv,
            f'Saved **{it.label}** for future forms.{extra} Say "show my saved form details" to review or "forget saved {it.label.lower()}" to delete it.',
        )
    if SHOW_SAVED.match(text):
        rows = form_vault.items(db, user)
        if not rows:
            return await _say_conv(
                db,
                user,
                device_id,
                conv,
                'You have no saved form details. Say `save for forms: Phone number: +92 300 1234567`, or finish a form and say "save my details".',
            )
        lines = ["**Your saved form details**"] + [
            f"- {i.label}: {'(sensitive, hidden)' if i.sensitive else i.value} — {i.source}"
            + (" — asked each time" if (i.sensitive or not i.allow_auto_use) else "")
            for i in rows
        ]
        return await _say_conv(db, user, device_id, conv, "\n".join(lines))
    m = FORGET_SAVED.match(text)
    if m:
        n = form_vault.delete(db, user, m.group("label"))
        return await _say_conv(
            db,
            user,
            device_id,
            conv,
            f'Deleted the saved detail "{m.group("label")}".'
            if n
            else f'I have no saved detail called "{m.group("label")}".',
        )
    if TEMPLATE_LIST.match(text):
        ts = form_vault.templates_for(db, user)
        return await _say_conv(
            db,
            user,
            device_id,
            conv,
            "**Form templates**\n" + "\n".join(f"- {t.name} ({t.domain})" for t in ts)
            if ts
            else 'You have no form templates. Fill a form, then say "save this form as a template <name>".',
        )
    m = TEMPLATE_DELETE.match(text)
    if m:
        rows = [t for t in form_vault.templates_for(db, user) if _norm(t.name) == _norm(m.group("name"))]
        for t in rows:
            db.delete(t)
        db.commit()
        return await _say_conv(
            db,
            user,
            device_id,
            conv,
            f'Deleted the template "{m.group("name")}".' if rows else f'No template called "{m.group("name")}".',
        )
    if s is None:
        return None
    if SAVE_DETAILS.match(text):
        saved, skipped = [], []
        for f in fields_of(db, s):
            v = value_of(f)
            if (
                f.value_source not in ("user_message", "user_edit")
                or v in (None, "", [])
                or f.field_type in ("file", "checkbox", "checkbox_group")
                or is_sensitive(f)
            ):
                continue
            try:
                it = form_vault.upsert(
                    db,
                    user,
                    f.label.rstrip(" *"),
                    v if isinstance(v, str) else ", ".join(map(str, v)),
                    f"form:{s.domain}",
                )
                (skipped if it.sensitive else saved).append(it.label)
            except ValueError:
                skipped.append(f.label.rstrip(" *"))
        return await _say(
            db,
            user,
            s,
            ("Saved for future forms: " + ", ".join(saved) + ". " if saved else "Nothing new to save. ")
            + (
                "These look sensitive and are saved to be asked each time: " + ", ".join(skipped) + "."
                if skipped
                else ""
            ),
        )
    m = USE_SAVED.match(text)
    if m:
        rows = [i for i in form_vault.items(db, user) if _norm(m.group("label")) in _norm(i.label)]
        if len(rows) != 1:
            return await _say(
                db,
                user,
                s,
                f'I have {"no" if not rows else len(rows)} saved detail(s) matching "{m.group("label")}".'
                + (" Be more specific." if rows else ""),
            )
        target = next(
            (x for x in fields_of(db, s) if form_vault.match(rows, x.label)[0] is not None and x.field_type != "file"),
            None,
        )
        if target is None:
            return await _say(db, user, s, f"No field in this form asks for {rows[0].label}.")
        await set_field(db, user, s, target.stable_key, rows[0].value, source="saved_profile")
        return await _say(db, user, s, f"Using your saved **{rows[0].label}** for **{target.label.rstrip(' *')}**.")
    m = TEMPLATE_SAVE.match(text)
    if m:
        saved_keys = {}
        items_by_val = {i.value: i for i in form_vault.items(db, user)}
        for f in fields_of(db, s):
            if f.value_source == "saved_profile" and str(value_of(f)) in items_by_val:
                saved_keys[f.stable_key] = items_by_val[str(value_of(f))].item_key
        t = form_vault.save_template(
            db, user, (m.group("name") or s.form_title or s.domain), s.domain, fields_of(db, s), saved_keys
        )
        return await _say(
            db,
            user,
            s,
            f"Saved the template **{t.name}** for {t.domain}: it remembers which saved details answer which questions and which documents the form wants, "
            "never the answers themselves. Next time the form is read fresh and you review and approve it again.",
        )
    m = FIND_DOC.match(text)
    if m:
        doc = _DOC_KEY.get(re.sub(r"\s+", " ", m.group("doc").lower()), "cv")
        fld = None
        if m.group("field") or [f for f in fields_of(db, s) if f.field_type == "file"]:
            try:
                fld = _file_field(db, s, m.group("field")).stable_key
            except FormError:
                fld = None
        await _dispatch(
            db,
            user,
            s,
            "file_find",
            {"doc_type": doc},
            f"Look for your {doc.replace('_', ' ')}",
            "file_find",
            field=fld,
        )
        return True
    return None


async def _pick_candidate(db, user, text, conv, s):
    last = (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant")
        .order_by(Message.id.desc())
        .first()
    )
    if last is None or not last.meta:
        return None
    meta = _load(last.meta, {}) or {}
    m = PICK.match(text)
    if meta.get("kind") != "form_file_candidates" or meta.get("done") or not m:
        return None
    n = int(m.group("n"))
    if not 1 <= n <= len(meta["candidates"]):
        return await _say(db, user, s, f"Pick a number from 1 to {len(meta['candidates'])}.")
    meta["done"] = True
    last.meta = json.dumps(meta)
    db.commit()
    c = meta["candidates"][n - 1]
    key = meta.get("field") or _file_field(db, s, None).stable_key
    await add_attachment(db, user, s, key, "pc", path=c["path"])
    return True


async def resume_pending(db: Session, user: User, conv: Conversation, device_id: int) -> bool:
    """The browser profile is connected now: start the form the user asked for before choosing it (once)."""
    for m in (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant", Message.meta.isnot(None))
        .order_by(Message.id.desc())
        .limit(40)
    ):
        try:
            meta = json.loads(m.meta)
        except ValueError:
            continue
        if meta.get("kind") != "form_pending":
            continue
        if meta.get("done"):
            return False
        meta["done"] = True
        m.meta = json.dumps(meta)
        db.commit()
        if not conv.browser_install_id or active_session(db, conv) is not None:
            return False
        try:
            await start(db, user, conv, device_id, meta["url"], meta.get("rest") or "")
        except FormError as exc:
            await _say_conv(db, user, device_id, conv, exc.message)
        return True
    return False


# ---------------------------------------------------------------- asking for the optional fields, one at a time

ONE_BY_ONE = True  # required fields are asked one at a time too (False: one list of everything missing)
ASK_OPTIONAL = True  # after the required ones: ask for every other field too (skip / skip all leave it empty)
_SKIP = re.compile(r"^\s*(?:skip|pass|no\s+answer|leave\s+(?:it\s+)?(?:empty|blank)|next|-|n/?a)\s*[.!]*$", re.I)
_SKIP_ALL = re.compile(
    r"^\s*(?:skip\s+all|that'?s\s+all|done|nothing\s+else|no\s+more|leave\s+the\s+rest(?:\s+empty)?|go\s+ahead)\s*[.!]*$",
    re.I,
)
_YES = re.compile(r"^\s*(?:yes|y|yeah|true|tick|check|checked|on|agree)\s*[.!]*$", re.I)
_NO = re.compile(r"^\s*(?:no|n|nope|false|untick|off)\s*[.!]*$", re.I)


def _optional_queue(db, s) -> list:
    done = set(_pj(s).get("opt_done") or [])
    out = []
    for f in fields_of(db, s):
        m = meta_of(f)
        if not m.get("on_page") or f.required or f.stable_key in done or f.field_type == "file":
            continue
        if is_sensitive(f) or m.get("unsupported") or m.get("disabled") or value_of(f) not in (None, "", []):
            continue
        out.append(f)
    return out


async def _ask_field(db, user, s, f, left: int, required: bool = False) -> None:
    m = meta_of(f)
    opts = m.get("options") or []
    pj = _pj(s)
    pj["asking"] = f.stable_key
    _set_pj(db, s, pj)
    await set_status(db, s, "WAITING_FOR_USER_INPUT")
    name = f.label.rstrip(" *")
    if f.field_type in ("select", "radio", "listbox") and opts:
        how = "Choose one (reply with its number or name):\n" + "\n".join(
            f"{i}. {o}" for i, o in enumerate(opts[:20], 1)
        )
    elif f.field_type in ("checkbox_group", "multiselect") and opts:
        how = "Choose one or more (numbers or names, separated by commas):\n" + "\n".join(
            f"{i}. {o}" for i, o in enumerate(opts[:20], 1)
        )
    elif f.field_type == "checkbox":
        how = "Tick it? Reply `yes` or `no`."
    elif f.field_type == "textarea":
        how = "Type the text to write there."
    else:
        how = "Type what to write there."
    tail = (
        "This one is required." if required else "Say `skip` to leave it empty, or `skip all` to leave the rest empty."
    )
    await _say(
        db,
        user,
        s,
        f"**{name}** ({'required' if required else 'optional'}, {left} left)\n{how}\n\n{tail}",
        meta={
            "kind": "form_question",
            "field": f.stable_key,
            "field_type": f.field_type,
            "label": name,
            "options": (["yes", "no"] if f.field_type == "checkbox" else opts[:20]),
            "multi": f.field_type in ("checkbox_group", "multiselect"),
            "required": required,
        },
    )


def _pick_options(f, text: str):
    """The chosen option(s) of a choice field from "2", "Python, Go", "1 and 3"; None when something is not one of the options."""
    opts = meta_of(f).get("options") or []
    parts = [p.strip() for p in re.split(r",|;|\band\b|\n", text) if p.strip()] or [text.strip()]
    chosen = []
    for p in parts:
        o = opts[int(p) - 1] if p.isdigit() and 1 <= int(p) <= len(opts) else _fit_option(f, p)
        if not o:
            return None
        chosen.append(o)
    return chosen


async def _answer_question(db, user, s, text: str):
    pj = _pj(s)
    key = pj.get("asking")
    f = next((x for x in fields_of(db, s) if x.stable_key == key), None)
    done = list(pj.get("opt_done") or [])
    if f is None:
        pj["asking"] = None
        _set_pj(db, s, pj)
        return await _next_step(db, user, s)
    if f.required and (_SKIP_ALL.match(text) or _SKIP.match(text)):
        return await _say(
            db,
            user,
            s,
            f'**{f.label.rstrip(" *")}** is required, so it cannot be skipped. Please answer it (or say "cancel the form").',
        )
    if _SKIP_ALL.match(text):
        done += [x.stable_key for x in _optional_queue(db, s)]
    elif _SKIP.match(text):
        done.append(key)
    else:
        value = None
        if f.field_type in ("select", "radio", "listbox"):
            c = _pick_options(f, text)
            if not c or len(c) != 1:
                return await _say(
                    db,
                    user,
                    s,
                    "That is not one of the choices. Reply with a number or a name from the list, or `skip`.",
                )
            value = c[0]
        elif f.field_type in ("checkbox_group", "multiselect"):
            value = _pick_options(f, text)
            if not value:
                return await _say(
                    db,
                    user,
                    s,
                    "Some of those are not choices. Reply with numbers or names from the list, separated by commas, or `skip`.",
                )
        elif f.field_type == "checkbox":
            if not (_YES.match(text) or _NO.match(text)):
                return await _say(db, user, s, "Reply `yes` to tick it or `no` to leave it unticked.")
            value = bool(_YES.match(text))
        else:
            value = text.strip().strip("\"'")
        _apply(db, s, {key: (value, "exact")}, "user_message")
        await bump_draft(db, s, "answer added")
        done.append(key)
    pj = _pj(s)
    pj["opt_done"], pj["asking"] = sorted(set(done)), None
    _set_pj(db, s, pj)
    return await _next_step(db, user, s)


async def handle(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str
):
    """Returns a Command when a task was started, True when the message was answered here, else None."""
    if conv is None or device_id is None:
        return None
    s = active_session(db, conv)
    try:
        vr = await _vault_chat(db, user, device_id, text, conv, s)
    except FormError as exc:
        return await (_say(db, user, s, exc.message) if s else _say_conv(db, user, device_id, conv, exc.message))
    if vr is not None:
        return vr
    if s is not None:
        try:
            picked = await _pick_candidate(db, user, text, conv, s)
        except FormError as exc:
            return await _say(db, user, s, exc.message)
        if picked is not None:
            return picked
    urls = _URL.findall(text)
    if s is not None and urls and START.match(text):
        return await _say(
            db,
            user,
            s,
            f"A form is already in progress in this chat ({s.domain}, {s.workflow_status.lower().replace('_', ' ')}). "
            'Finish it, or say "cancel the form" before starting another.',
        )
    if s is None:
        if urls and START.match(text):
            rest = _URL.sub("", text).strip()
            try:
                s = await start(db, user, conv, device_id, urls[0].rstrip(".,)"), rest)
            except FormError as exc:
                from app.services.email_chat import _say as say

                if (
                    exc.code == "no_browser"
                ):  # remembered: the form starts by itself once the browser profile is connected
                    await say(
                        db,
                        user,
                        device_id,
                        conv,
                        "Which browser should I open this form in? I will find the browsers on your PC; "
                        "pick one and I will open the form and fill it step by step with you.",
                        meta={"kind": "form_pending", "url": urls[0].rstrip(".,)"), "rest": rest, "done": False},
                    )
                    from app.services import browser_chat

                    return await browser_chat.dispatch(
                        db,
                        user,
                        device_id,
                        conv,
                        "discover",
                        {},
                        "Find the browsers on this PC",
                        {"kind": "discover", "browser": None},
                        source,
                    )
                return await say(db, user, device_id, conv, exc.message)
            return db.query(Command).filter(Command.id == s.task_id).first()
        return None
    try:
        return await _chat_action(db, user, device_id, text, conv, s)
    except FormError as exc:
        return await _say(db, user, s, exc.message)


async def _chat_action(db, user, device_id, text, conv, s):
    if CANCEL.match(text):
        await cancel(db, user, s)
        return await _say(
            db,
            user,
            s,
            "Form cancelled"
            + (
                ". It may already have been sent."
                if s.status_reason and "may already" in s.status_reason
                else ". Nothing was submitted."
            ),
        )
    st = s.workflow_status
    if CHECK_RESULT.match(text) and st in ("RESULT_UNKNOWN", "SUBMITTING", "VERIFYING_SUBMISSION"):
        await check_result(db, user, s)
        return True
    if st == "WAITING_FOR_PAGE_CONFIRMATION" and PAGE_CONFIRM.match(text):
        await confirm_page(db, user, s)
        return True
    if RETRY.match(text) and st in ("BLOCKED",) + tuple(_EDITABLE):
        await retry(db, user, s)
        return True
    if st in (
        "OPENING_FORM",
        "DISCOVERING_FIELDS",
        "FILLING_FORM",
        "VALIDATING_FORM",
        "SUBMITTING",
        "VERIFYING_SUBMISSION",
        "URL_VALIDATION",
        "CREATED",
    ):
        if REVIEW.match(text) or APPROVE.match(text) or SUBMIT_NOW.match(text):
            return await _say(
                db,
                user,
                s,
                f"The form is {st.lower().replace('_', ' ')}. Please wait; I will post the review when it is ready.",
            )
        return None
    if REVIEW.match(text):
        await _review(db, user, s) if st in (
            "READY_FOR_REVIEW",
            "WAITING_FOR_APPROVAL",
            "APPROVAL_INVALIDATED",
        ) else await _next_step(db, user, s)
        return True
    if REVALIDATE.match(text):
        await revalidate(db, user, s)
        return True
    if CONFIRM_FINAL.match(text) and st == "WAITING_FOR_APPROVAL":
        await approve(db, user, s, s.draft_version, final_confirm=True)
        return await _say(
            db, user, s, "Final confirmation recorded for this exact draft. Say **submit** to send the form."
        )
    if APPROVE.match(text):
        if st not in ("READY_FOR_REVIEW", "WAITING_FOR_APPROVAL", "APPROVAL_INVALIDATED"):
            return await _say(
                db, user, s, 'The form is not ready for approval yet. Say "review" to see what is missing.'
            )
        if high_impact(s):
            raise FormError(
                "final_confirmation_required",
                "This form contains a declaration or agreement. Read it in the review, then say **I confirm** to approve and **submit** to send it.",
            )
        await approve(db, user, s, s.draft_version)
        await _say(
            db,
            user,
            s,
            "Approved exactly this draft (valid for 30 minutes; any change cancels it). Sending the form now.",
        )
        await submit(db, user, s)
        return True
    if SUBMIT_NOW.match(text):
        if st == "WAITING_FOR_APPROVAL":
            await submit(db, user, s)
            return True
        return await _say(
            db, user, s, 'I submit only after you approve the reviewed draft. Say "review", then **approve**.'
        )
    m = ATTACH_CHAT.match(text)
    if m:
        f = _file_field(db, s, m.group("field"))
        await add_attachment(db, user, s, f.stable_key, "chat", file_id=m.group("id"))
        return True
    m = ATTACH.match(text)
    if m:
        f = _file_field(db, s, m.group("field"))
        await add_attachment(db, user, s, f.stable_key, "pc", path=m.group("path").strip())
        return True
    m = SET.match(text)
    if m:
        f, _ = match_field(fields_of(db, s), m.group("label"))
        if f is None:
            return await _say(
                db,
                user,
                s,
                f'I don\'t see a field called "{m.group("label")}". Fields: '
                + ", ".join(x.label.rstrip(" *") for x in fields_of(db, s)[:15])
                + ".",
            )
        await set_field(db, user, s, f.stable_key, m.group("value").strip().strip("\"'"))
        return True
    fields = fields_of(db, s)
    parsed = parse_answers(text, fields)
    if st == "WAITING_FOR_USER_INPUT" and _pj(s).get("asking") and not parsed["values"]:
        await _answer_question(db, user, s, text)
        return True
    if parsed["values"]:
        _apply(db, s, parsed["values"], "user_message")
        await bump_draft(db, s, "answers added")
        if st in ("WAITING_FOR_USER_INPUT", "WAITING_FOR_FILES", "MAPPING_FIELDS"):
            await _next_step(db, user, s)
        else:
            await set_status(db, s, "FILLING_FORM") if "FILLING_FORM" in TRANSITIONS[st] else None
            await _fill(db, user, s)
        return True
    return None


def _file_field(db, s, label: Optional[str]) -> FormField:
    files = [f for f in fields_of(db, s) if f.field_type == "file" and meta_of(f).get("on_page")]
    if label:
        f, _ = match_field([x for x in fields_of(db, s)] + [], label)
        hit = [x for x in files if _norm(label) in _norm(x.label) or _norm(x.stable_key) == _norm(label)]
        if len(hit) == 1:
            return hit[0]
        if f is not None and f.field_type == "file":
            return f
        raise FormError("ambiguous", "Which upload field? " + ", ".join(x.label.rstrip(" *") for x in files))
    if len(files) == 1:
        return files[0]
    raise FormError(
        "ambiguous",
        "This form has "
        + (str(len(files)) if files else "no")
        + " upload fields. Say which: `attach <path> to <field>`"
        + (": " + ", ".join(x.label.rstrip(" *") for x in files) if files else "."),
    )
