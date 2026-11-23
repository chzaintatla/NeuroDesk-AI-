"""Email summaries and email digest schedules (AI reading of the user's mail, delivered into chats).

Every route needs a signed-in user and only ever touches that user's own accounts, schedules and executions
(another user's ids answer 404, never 403, so their existence is not revealed). Errors come back as
{"detail": {"code": "...", "message": "..."}} with a stable code (EMAIL_ACCOUNT_NOT_CONNECTED, INVALID_DATE_RANGE, ...).
The work itself lives in app/services/email_digest.py, shared with the chat and the scheduler.
"""

import asyncio
import json
import logging
from datetime import datetime
from typing import List, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field, field_validator
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.db import SessionLocal
from app.database.models import EmailAccount, EmailDigestExecution, EmailDigestSchedule, User
from app.services import conversation_service, email_digest as dg, gmail_service

log = logging.getLogger("neurodesk.email_digest")
router = APIRouter(prefix="/email", tags=["Email digest"])
MAX_SCHEDULES = 20
_STATUS = {
    "EMAIL_ACCOUNT_NOT_CONNECTED": 404,
    "EMAIL_ACCOUNT_UNAUTHORIZED": 401,
    "EMAIL_PROVIDER_UNAVAILABLE": 503,
    "EMAIL_RATE_LIMITED": 429,
    "INVALID_DATE_RANGE": 400,
    "SCHEDULE_CREATION_FAILED": 400,
    "DESTINATION_CONVERSATION_UNAVAILABLE": 400,
    "ACCOUNT_REQUIRED": 400,
}


def _http(exc: dg.DigestError) -> HTTPException:
    return HTTPException(status_code=_STATUS.get(exc.code, 502), detail={"code": exc.code, "message": exc.message})


def _bad(code: str, message: str, status: int = 400) -> HTTPException:
    return HTTPException(status_code=status, detail={"code": code, "message": message})


# ---------------------------------------------------------------- accounts


@router.get("/accounts")
def accounts(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Connected email accounts with status, scopes and last summary time. Never a token."""
    return dg.list_accounts(db, user.id)


@router.get("/accounts/{account_id}")
def account(account_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    a = db.query(EmailAccount).filter(EmailAccount.id == account_id, EmailAccount.user_id == user.id).first()
    if a is None:
        raise _bad("EMAIL_ACCOUNT_NOT_CONNECTED", "Email account not found.", 404)
    return dg.account_out(db, a)


@router.get("/accounts/{account_id}/labels")
async def account_labels(account_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The account's Gmail labels (folders) the user can summarise: system folders first, then their own. Names only, never mail."""
    a = db.query(EmailAccount).filter(EmailAccount.id == account_id, EmailAccount.user_id == user.id).first()
    if a is None:
        raise _bad("EMAIL_ACCOUNT_NOT_CONNECTED", "Email account not found.", 404)
    try:
        return {
            "account_id": a.id,
            "labels": await asyncio.get_running_loop().run_in_executor(None, gmail_service.list_labels, db, a),
        }
    except gmail_service.GmailError as exc:
        raise _bad(dg._code_of(exc), exc.message, 401 if exc.code == "reconnect" else 502)


# ---------------------------------------------------------------- manual summaries


class Filters(BaseModel):
    unread: bool = False
    important: bool = False
    needs_response: bool = False
    sender: str = Field("", max_length=80)
    subject: str = Field("", max_length=80)
    keyword: str = Field("", max_length=80)
    label: str = Field("", max_length=80)  # a Gmail label / folder name (see GET /email/accounts/{id}/labels)


class SummarizeIn(BaseModel):
    account_ids: List[int] = []
    strategy: str = "today"
    start: Optional[str] = None
    end: Optional[str] = None
    filters: Filters = Filters()
    tz_name: Optional[str] = Field(None, max_length=64)
    tz_offset_minutes: int = Field(0, ge=-840, le=840)
    format: Literal["detailed", "brief"] = "detailed"
    conversation_id: Optional[int] = None  # where to put the summary; omitted: the "Email Summaries" chat
    wait: bool = False  # true: answer when finished; false: answer at once, poll the execution

    @field_validator("strategy")
    @classmethod
    def _strategy(cls, v):
        if v not in dg.STRATEGIES:
            raise ValueError("unknown strategy")
        return v


def _spec(db: Session, user: User, body: SummarizeIn) -> dict:
    accounts_ = dg.resolve_accounts(db, user.id, body.account_ids or None)
    if not accounts_:
        raise dg.DigestError(
            "ACCOUNT_REQUIRED", "You have more than one email account connected. Choose which one to summarise."
        )
    return {
        "account_ids": [a.id for a in accounts_],
        "strategy": body.strategy,
        "start": body.start,
        "end": body.end,
        "filters": body.filters.model_dump(),
        "tz_name": body.tz_name,
        "tz_offset": body.tz_offset_minutes,
        "format": body.format,
        "name": "Email summary",
    }


async def _background(execution_id: int, user_id: int, conversation_id: int, spec: dict) -> None:
    db = SessionLocal()
    try:
        ex = db.get(EmailDigestExecution, execution_id)
        user = db.get(User, user_id)
        outcome = await dg.run_pipeline(db, user, ex, spec)
        conv = conversation_service.get_owned(db, user_id, conversation_id) or dg.default_conversation(db, user_id)
        await dg.deliver(db, user_id, conv, ex, outcome)
        if outcome.status != "failed":
            await dg.emit(
                db, user_id, "completed", ex, summary_message_id=ex.summary_message_id, total_emails=ex.total_emails
            )
    except Exception:  # noqa: BLE001
        log.exception("background email summary %s failed", execution_id)
    finally:
        db.close()


@router.post("/summarize")
async def summarize(body: SummarizeIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Summarise emails and put the result in a chat. The same pipeline as typing it in the chat."""
    try:
        spec = _spec(db, user, body)
        conv = (
            conversation_service.get_owned(db, user.id, body.conversation_id)
            if body.conversation_id
            else dg.default_conversation(db, user.id)
        )
        if conv is None:
            raise dg.DigestError("DESTINATION_CONVERSATION_UNAVAILABLE", "That chat was not found.")
        ex = dg.create_execution(db, user.id, spec, "mail", conv.id)
    except dg.DigestError as exc:
        raise _http(exc)
    dg.audit(db, user.id, "email_digest_requested", f"execution {ex.id} accounts {spec['account_ids']}")
    if body.wait:
        await _background(ex.id, user.id, conv.id, spec)
        db.refresh(ex)
    else:
        asyncio.create_task(_background(ex.id, user.id, conv.id, spec))
    return dg.execution_out(ex, with_result=body.wait)


@router.post("/summarize/preview")
async def preview(body: SummarizeIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """What a summary would read: the emails that match (sender, subject, date, flags), without AI and without saving anything."""
    from fastapi.concurrency import run_in_threadpool

    try:
        spec = _spec(db, user, body)
        tz = dg.tz_for(body.tz_name, body.tz_offset_minutes)
        start, end, label = dg.resolve_period(body.strategy, tz, datetime.utcnow(), body.start, body.end)
        accs = dg.resolve_accounts(db, user.id, spec["account_ids"])
    except dg.DigestError as exc:
        raise _http(exc)
    found = await run_in_threadpool(dg.retrieve, db, accs, start, end, spec["filters"])
    return {
        "period_label": label,
        "timezone": dg.tz_label(tz),
        "complete": found.complete,
        "failed_messages": found.failed_messages,
        "errors": {k: {"code": c, "message": m} for k, (c, m) in found.account_errors.items()},
        "duplicates_removed": found.duplicates,
        "total_emails": len(found.messages),
        "threads": len(dg.build_threads(found.messages)) if found.messages else 0,
        "emails": [
            {
                "id": m["id"],
                "thread_id": m.get("thread_id"),
                "account": m["account"],
                "subject": m.get("subject"),
                "from": m.get("from"),
                "received_local": dg._local(m.get("received_at"), tz),
                "unread": m.get("unread"),
                "important": m.get("important"),
                "attachments": [a["name"] for a in m.get("attachments") or []],
                "link": m.get("link"),
            }
            for m in found.messages[:100]
        ],
    }


# ---------------------------------------------------------------- schedules


class ScheduleIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    account_ids: List[int] = []
    summary_type: Literal["all", "unread", "important", "needs_response"] = "all"
    filters: Optional[Filters] = None
    date_strategy: str = "yesterday"
    custom_start: Optional[str] = None
    custom_end: Optional[str] = None
    frequency: Literal["once", "daily", "weekdays", "weekly", "monthly", "custom"] = "daily"
    run_time: str = "08:00"
    run_date: Optional[str] = None
    weekdays: List[int] = []
    day_of_month: int = Field(1, ge=1, le=31)
    tz_name: Optional[str] = Field(None, max_length=64)
    tz_offset_minutes: int = Field(0, ge=-840, le=840)
    destination_mode: Literal["existing", "dedicated", "default"] = "default"
    destination_conversation_id: Optional[int] = None
    summary_format: Literal["detailed", "brief"] = "detailed"
    notify: bool = True
    is_enabled: bool = True

    @field_validator("date_strategy")
    @classmethod
    def _strategy(cls, v):
        if v not in dg.STRATEGIES or v == "date":
            raise ValueError("unknown date strategy")
        return v

    @field_validator("weekdays")
    @classmethod
    def _days(cls, v):
        if any(d < 0 or d > 6 for d in v):
            raise ValueError("weekdays are 0 (Monday) to 6 (Sunday)")
        return sorted(set(v))


class SchedulePatch(BaseModel):
    name: Optional[str] = Field(None, min_length=1, max_length=80)
    account_ids: Optional[List[int]] = None
    summary_type: Optional[Literal["all", "unread", "important", "needs_response"]] = None
    filters: Optional[Filters] = None
    date_strategy: Optional[str] = None
    custom_start: Optional[str] = None
    custom_end: Optional[str] = None
    frequency: Optional[Literal["once", "daily", "weekdays", "weekly", "monthly", "custom"]] = None
    run_time: Optional[str] = None
    run_date: Optional[str] = None
    weekdays: Optional[List[int]] = None
    day_of_month: Optional[int] = Field(None, ge=1, le=31)
    tz_name: Optional[str] = Field(None, max_length=64)
    tz_offset_minutes: Optional[int] = Field(None, ge=-840, le=840)
    destination_mode: Optional[Literal["existing", "dedicated", "default"]] = None
    destination_conversation_id: Optional[int] = None
    summary_format: Optional[Literal["detailed", "brief"]] = None
    notify: Optional[bool] = None
    is_enabled: Optional[bool] = None


def _sched_out(db: Session, s: EmailDigestSchedule) -> dict:
    iso = lambda d: (d.isoformat() + "Z") if d else None  # noqa: E731
    tz = dg.tz_for(s.tz_name, s.tz_offset_minutes)
    ids = json.loads(s.account_ids or "[]")
    emails = (
        [a.email for a in db.query(EmailAccount).filter(EmailAccount.id.in_(ids), EmailAccount.user_id == s.user_id)]
        if ids
        else []
    )
    last = (
        db.query(EmailDigestExecution)
        .filter(EmailDigestExecution.schedule_id == s.id)
        .order_by(EmailDigestExecution.id.desc())
        .first()
    )
    return {
        "id": s.id,
        "name": s.name,
        "type": "email_summary",
        "account_ids": ids,
        "accounts": emails,
        "summary_type": s.summary_type,
        "filters": json.loads(s.filters_json or "{}"),
        "date_strategy": s.date_strategy,
        "custom_start": s.custom_start,
        "custom_end": s.custom_end,
        "frequency": s.frequency,
        "run_time": s.run_time,
        "run_date": s.run_date,
        "weekdays": json.loads(s.weekdays_json or "[]"),
        "day_of_month": s.day_of_month,
        "tz_name": s.tz_name,
        "tz_offset_minutes": s.tz_offset_minutes,
        "timezone": dg.tz_label(tz),
        "destination_mode": s.destination_mode,
        "destination_conversation_id": s.destination_conversation_id,
        "summary_format": s.summary_format,
        "notify": bool(s.notify),
        "is_enabled": bool(s.is_enabled),
        "next_run_at": iso(s.next_run_at),
        "last_run_at": iso(s.last_run_at),
        "last_status": s.last_status,
        "last_execution": dg.execution_out(last) if last else None,
    }


def _owned(db: Session, user: User, schedule_id: int) -> EmailDigestSchedule:
    s = (
        db.query(EmailDigestSchedule)
        .filter(EmailDigestSchedule.id == schedule_id, EmailDigestSchedule.user_id == user.id)
        .first()
    )
    if s is None:
        raise _bad("SCHEDULE_NOT_FOUND", "Schedule not found.", 404)
    return s


def _validate(db: Session, user: User, s: EmailDigestSchedule, data: dict) -> None:
    """Applies and checks fields on `s`; raises DigestError with a precise reason."""
    if "account_ids" in data:
        ids = list(dict.fromkeys(data["account_ids"] or []))
        if not ids:
            mine = db.query(EmailAccount).filter(EmailAccount.user_id == user.id).all()
            if len(mine) != 1:
                raise dg.DigestError(
                    "SCHEDULE_CREATION_FAILED", "Choose which email account(s) this schedule should summarise."
                )
            ids = [mine[0].id]
        dg.resolve_accounts(db, user.id, ids)  # raises if any is not this user's
        s.account_ids = json.dumps(ids)
    if data.get("tz_name"):
        if getattr(dg.tz_for(data["tz_name"], 0), "key", None) != data["tz_name"]:
            raise dg.DigestError("SCHEDULE_CREATION_FAILED", f"Unknown timezone '{data['tz_name']}'.")
    mapping = {
        "name": "name",
        "summary_type": "summary_type",
        "date_strategy": "date_strategy",
        "custom_start": "custom_start",
        "custom_end": "custom_end",
        "frequency": "frequency",
        "run_time": "run_time",
        "run_date": "run_date",
        "day_of_month": "day_of_month",
        "tz_name": "tz_name",
        "tz_offset_minutes": "tz_offset_minutes",
        "summary_format": "summary_format",
    }
    for k, col in mapping.items():
        if k in data:
            setattr(s, col, data[k])
    if "filters" in data:
        f = data["filters"] or {}
        s.filters_json = json.dumps({k: f.get(k, "") for k in ("label", "sender", "subject", "keyword")})
    if "weekdays" in data:
        s.weekdays_json = json.dumps(data["weekdays"] or [])
    if "notify" in data:
        s.notify = 1 if data["notify"] else 0
    if "is_enabled" in data:
        s.is_enabled = 1 if data["is_enabled"] else 0
    if s.date_strategy == "custom":
        dg.resolve_period(
            "custom", dg.tz_for(s.tz_name, s.tz_offset_minutes), None, s.custom_start, s.custom_end
        )  # INVALID_DATE_RANGE
    # destination
    mode = data.get("destination_mode", s.destination_mode)
    if mode == "existing":
        cid = data.get("destination_conversation_id", s.destination_conversation_id)
        if cid is None or conversation_service.get_owned(db, user.id, cid) is None:
            raise dg.DigestError("DESTINATION_CONVERSATION_UNAVAILABLE", "Pick one of your chats as the destination.")
        s.destination_conversation_id = cid
    elif mode == "dedicated" and ("destination_mode" in data or s.destination_conversation_id is None):
        s.destination_conversation_id = conversation_service.create(db, user.id, f"Email Digest: {s.name}").id
    elif mode == "default":
        s.destination_conversation_id = dg.default_conversation(db, user.id).id
    s.destination_mode = mode


def _plan_next(s: EmailDigestSchedule) -> None:
    s.next_run_at = dg.schedule_next(s) if s.is_enabled else None
    if s.is_enabled and s.next_run_at is None:
        raise dg.DigestError("SCHEDULE_CREATION_FAILED", "That time has already passed. Pick a time in the future.")
    s.updated_at = datetime.utcnow()


@router.get("/digest-schedules")
def list_schedules(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    rows = (
        db.query(EmailDigestSchedule)
        .filter(EmailDigestSchedule.user_id == user.id)
        .order_by(EmailDigestSchedule.id)
        .all()
    )
    return [_sched_out(db, s) for s in rows]


@router.post("/digest-schedules")
def create_schedule(body: ScheduleIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    if db.query(EmailDigestSchedule).filter(EmailDigestSchedule.user_id == user.id).count() >= MAX_SCHEDULES:
        raise _bad("SCHEDULE_CREATION_FAILED", f"You can have up to {MAX_SCHEDULES} email digest schedules.")
    s = EmailDigestSchedule(user_id=user.id)
    data = body.model_dump()
    data["filters"] = body.filters.model_dump() if body.filters else {}
    try:
        _validate(db, user, s, data)
        _plan_next(s)
    except dg.DigestError as exc:
        db.rollback()
        raise _http(exc)
    db.add(s)
    db.commit()
    db.refresh(s)
    dg.audit(db, user.id, "email_schedule_created", f"schedule {s.id} {s.frequency} {s.run_time} {s.date_strategy}")
    return _sched_out(db, s)


@router.get("/digest-schedules/{schedule_id}")
def get_schedule(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return _sched_out(db, _owned(db, user, schedule_id))


@router.patch("/digest-schedules/{schedule_id}")
def patch_schedule(
    schedule_id: int, body: SchedulePatch, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    s = _owned(db, user, schedule_id)
    data = body.model_dump(exclude_unset=True)
    if "filters" in data and body.filters is not None:
        data["filters"] = body.filters.model_dump()
    if "date_strategy" in data and (data["date_strategy"] not in dg.STRATEGIES or data["date_strategy"] == "date"):
        raise _bad("SCHEDULE_CREATION_FAILED", "Unknown date strategy.")
    try:
        _validate(db, user, s, data)
        _plan_next(s)
    except dg.DigestError as exc:
        db.rollback()
        raise _http(exc)
    db.commit()
    dg.audit(db, user.id, "email_schedule_updated", f"schedule {s.id}")
    return _sched_out(db, s)


def _set_enabled(db: Session, user: User, schedule_id: int, on: bool) -> dict:
    s = _owned(db, user, schedule_id)
    s.is_enabled = 1 if on else 0
    try:
        _plan_next(s)
    except dg.DigestError as exc:
        db.rollback()
        raise _http(exc)
    db.commit()
    dg.audit(db, user.id, "email_schedule_resumed" if on else "email_schedule_paused", f"schedule {s.id}")
    return _sched_out(db, s)


@router.post("/digest-schedules/{schedule_id}/pause")
def pause(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return _set_enabled(db, user, schedule_id, False)


@router.post("/digest-schedules/{schedule_id}/resume")
def resume(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return _set_enabled(db, user, schedule_id, True)


@router.post("/digest-schedules/{schedule_id}/run-now")
async def run_now(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Runs the schedule's summary immediately (its timetable is unchanged) through the same pipeline."""
    s = _owned(db, user, schedule_id)
    ex = await dg.run_now(db, s)
    return {"schedule": _sched_out(db, s), "execution": dg.execution_out(ex, with_result=False)}


@router.delete("/digest-schedules/{schedule_id}")
def delete_schedule(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _owned(db, user, schedule_id)
    db.query(EmailDigestExecution).filter(EmailDigestExecution.schedule_id == s.id).update(
        {"schedule_id": None}
    )  # history stays, detached
    db.delete(s)
    db.commit()
    dg.audit(db, user.id, "email_schedule_deleted", f"schedule {schedule_id}")
    return {"message": "Schedule deleted"}


# ---------------------------------------------------------------- executions


@router.get("/digest-schedules/{schedule_id}/executions")
def executions(
    schedule_id: int, limit: int = 30, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    s = _owned(db, user, schedule_id)
    rows = (
        db.query(EmailDigestExecution)
        .filter(EmailDigestExecution.schedule_id == s.id, EmailDigestExecution.user_id == user.id)
        .order_by(EmailDigestExecution.id.desc())
        .limit(max(1, min(limit, 100)))
        .all()
    )
    return [dg.execution_out(e) for e in rows]


@router.get("/digest-executions/{execution_id}")
def get_execution(execution_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The real state of one summary run (progress, counts, error, result): what an app restores after reconnecting."""
    e = (
        db.query(EmailDigestExecution)
        .filter(EmailDigestExecution.id == execution_id, EmailDigestExecution.user_id == user.id)
        .first()
    )
    if e is None:
        raise _bad("EXECUTION_NOT_FOUND", "Execution not found.", 404)
    return dg.execution_out(e, with_result=True)
