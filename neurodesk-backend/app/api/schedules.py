"""Scheduled tasks: "lock my PC every night at 11", "open my work apps on weekdays at 9".

A background loop (started with the server) checks every 30 seconds for schedules that are due and
sends them through exactly the same path as a command typed in the app: AI planner (or a fixed
quick action) -> permission engine -> queue -> desktop. Times are stored in UTC; the phone sends its
UTC offset so "09:00" means 9 AM where the user is.

Honest limits: the free Render plan sleeps the server when nobody is using it, so a schedule that
fires while it is asleep runs only if the server wakes within GRACE of the due time (a keep-alive
ping or a paid plan removes this limit). Tasks that need approval wait for it, so schedule things
the user has already set to "always allow".
"""

import asyncio
import json
import logging
import re
from datetime import datetime, timedelta
from typing import List, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException
from fastapi.concurrency import run_in_threadpool
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api import quick_actions
from app.api.deps import get_current_user, get_db
from app.database.db import SessionLocal
from app.database.models import Device, Schedule, TaskExecution, User
from app.security import permission_service
from app.services import schedule_permissions
from app.services.dispatch_service import create_and_dispatch
from app.services.notify_service import notify

log = logging.getLogger("neurodesk.schedules")
router = APIRouter(prefix="/schedules", tags=["Schedules"])

GRACE = timedelta(minutes=15)
TICK_SECONDS = 30
MAX_PER_USER = 50
_TIME = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


# ---------------------------------------------------------------- time maths


def _parse_time(t: str):
    m = _TIME.match(t or "")
    if not m:
        raise HTTPException(status_code=400, detail="Time must look like 08:30")
    return int(m.group(1)), int(m.group(2))


def compute_next_run(
    kind: str, run_time: str, days: List[int], run_date: Optional[str], tz_offset: int, after: datetime
) -> Optional[datetime]:
    """The next UTC moment strictly after `after` that this schedule should fire, or None if it never will."""
    hh, mm = _parse_time(run_time)
    offset = timedelta(minutes=tz_offset)
    local_now = after + offset

    if kind == "once":
        try:
            day = datetime.strptime(run_date or "", "%Y-%m-%d")
        except ValueError:
            raise HTTPException(status_code=400, detail="Pick a date for a one-time schedule")
        due = day.replace(hour=hh, minute=mm) - offset
        return due if due > after else None

    if kind == "daily":
        cand = local_now.replace(hour=hh, minute=mm, second=0, microsecond=0)
        if cand <= local_now:
            cand += timedelta(days=1)
        return cand - offset

    if kind == "weekly":
        wanted = set(days)
        if not wanted:
            raise HTTPException(status_code=400, detail="Pick at least one day of the week")
        for add in range(0, 8):
            cand = (local_now + timedelta(days=add)).replace(hour=hh, minute=mm, second=0, microsecond=0)
            if cand.weekday() in wanted and cand > local_now:
                return cand - offset
    raise HTTPException(status_code=400, detail="Unknown schedule type")


# ---------------------------------------------------------------- running a schedule


async def _dispatch(db: Session, schedule: Schedule) -> str:
    """Sends the schedule's task. Returns a short human status for the schedule list."""
    user = db.query(User).filter(User.id == schedule.user_id).first()
    device = db.query(Device).filter(Device.id == schedule.device_id, Device.user_id == schedule.user_id).first()
    if not user or not device:
        return "PC no longer exists"
    params, grants = schedule_permissions.split_params(schedule.params_json)
    # what the user approved when they created this schedule passes for this run (nobody is at the phone to answer a question)
    token = permission_service.SCHEDULED_GRANTS.set(frozenset(grants))
    try:
        if schedule.action_id:
            spec = quick_actions._ACTIONS.get(schedule.action_id)
            if not spec:
                return "That action no longer exists"
            label, plan = spec[4](params)
            command = await create_and_dispatch(db, user, device.id, label, plan, source="mobile")
        else:
            # the same pipeline as a typed chat message: rules, then the AI choosing registry tools
            from app.api.commands import plan_and_dispatch  # here: commands imports the scheduler indirectly

            command = await plan_and_dispatch(db, user, device.id, schedule.command, "mobile")
            if command.status == "clarification_needed":
                return "Could not understand the command"
            if command.status == "failed":
                ex = db.query(TaskExecution).filter(TaskExecution.command_id == command.id).first()
                return ("Not sent: " + (ex.result if ex and ex.result else "could not run it"))[:200]
    except HTTPException as exc:
        return f"Not sent: {exc.detail}"
    except Exception as exc:  # never let one bad schedule stop the loop
        log.exception("Schedule %s failed", schedule.id)
        return f"Error: {type(exc).__name__}"
    finally:
        permission_service.SCHEDULED_GRANTS.reset(token)
    return {
        "awaiting_permission": "Waiting for your approval",
        "denied": "Blocked by your permission settings",
    }.get(command.status, "Sent to your PC")


async def tick(now: Optional[datetime] = None) -> int:
    """Runs everything that is due. Returns how many schedules were fired."""
    now = now or datetime.utcnow()
    fired = 0
    db = SessionLocal()
    try:
        due = (
            db.query(Schedule)
            .filter(Schedule.enabled == 1, Schedule.next_run_at != None, Schedule.next_run_at <= now)
            .all()
        )  # noqa: E711
        for s in due:
            late = now - s.next_run_at
            run_it = late <= GRACE
            # Move on before dispatching so a slow dispatch can never make it fire twice.
            # A one-time schedule is finished once its moment has come (run or missed); others roll forward.
            nxt = (
                None
                if s.kind == "once"
                else compute_next_run(s.kind, s.run_time, _days(s), s.run_date, s.tz_offset_minutes or 0, now)
            )
            s.next_run_at = nxt
            if nxt is None:
                s.enabled = 0
            if run_it:
                s.last_run_at = now
                db.commit()
                s.last_status = await _dispatch(db, s)
                fired += 1
                await notify(
                    db, s.user_id, "Schedule ran", f"{s.name}: {s.last_status}", kind="schedule", device_id=s.device_id
                )
            else:
                s.last_status = "Missed: the server was asleep at the scheduled time"
                await notify(
                    db,
                    s.user_id,
                    "Schedule missed",
                    f"{s.name} did not run because the server was asleep.",
                    kind="schedule",
                    device_id=s.device_id,
                )
            db.commit()
    finally:
        db.close()
    try:  # email digest schedules share this loop (same persistent timetable, own execution records)
        from app.services import email_digest

        fired += await email_digest.tick_due(now)
    except Exception:
        log.exception("Email digest tick failed")
    return fired


async def scheduler_loop():
    log.info("Scheduler started (checks every %ss)", TICK_SECONDS)
    while True:
        try:
            await tick()
        except Exception:
            log.exception("Scheduler tick failed")
        await asyncio.sleep(TICK_SECONDS)


# ---------------------------------------------------------------- API


def _days(s: Schedule) -> List[int]:
    return [int(d) for d in (s.days or "").split(",") if d != ""]


def _out(s: Schedule) -> dict:
    params, grants = schedule_permissions.split_params(s.params_json)
    return {
        "id": s.id,
        "name": s.name,
        "command": s.command,
        "action_id": s.action_id,
        "grants": grants,
        "params": params,
        "device_id": s.device_id,
        "kind": s.kind,
        "time": s.run_time,
        "date": s.run_date,
        "days": _days(s),
        "enabled": bool(s.enabled),
        "tz_offset_minutes": s.tz_offset_minutes,
        "next_run_at": s.next_run_at.isoformat() + "Z" if s.next_run_at else None,
        "last_run_at": s.last_run_at.isoformat() + "Z" if s.last_run_at else None,
        "last_status": s.last_status,
    }


class ScheduleIn(BaseModel):
    name: str = Field(default="", max_length=80)
    command: str = Field(default="", max_length=300)
    action_id: Optional[str] = None
    params: Optional[dict] = None
    device_id: int
    kind: Literal["once", "daily", "weekly"]
    time: str
    date: Optional[str] = None
    days: List[int] = []
    tz_offset_minutes: int = Field(default=0, ge=-840, le=840)
    enabled: bool = True
    grants: List[
        str
    ] = []  # permission categories the user approved for this schedule (see services/schedule_permissions.py)


class SchedulePreviewIn(BaseModel):
    command: str = Field(default="", max_length=300)
    action_id: Optional[str] = None
    params: Optional[dict] = None
    device_id: int


class SchedulePatch(BaseModel):
    enabled: Optional[bool] = None


def _validate_task(body: ScheduleIn) -> str:
    """Checks what the schedule will run and returns a default name for it."""
    if body.action_id:
        spec = quick_actions._ACTIONS.get(body.action_id)
        if not spec:
            raise HTTPException(status_code=404, detail="Unknown action")
        params = {k: v for k, v in (body.params or {}).items() if isinstance(v, str)}
        label, _plan = spec[4](params)  # raises a clear 400 for bad values
        return label
    if len(body.command.strip()) < 3:
        raise HTTPException(status_code=400, detail='Say what to run, for example "Open Chrome"')
    return body.command.strip()[:80]


@router.get("/")
def list_schedules(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    rows = (
        db.query(Schedule)
        .filter(Schedule.user_id == user.id)
        .order_by(Schedule.next_run_at.is_(None), Schedule.next_run_at)
        .all()
    )
    return [_out(s) for s in rows]


@router.post("/preview")
async def preview_schedule(
    body: SchedulePreviewIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    """What this task will need permission for, so the phone can ask for all of it now (before the schedule is saved)."""
    if not db.query(Device).filter(Device.id == body.device_id, Device.user_id == user.id).first():
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    return await run_in_threadpool(
        schedule_permissions.analyse, db, user, body.device_id, body.command, body.action_id, body.params
    )


@router.post("/")
async def create_schedule(body: ScheduleIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    if db.query(Schedule).filter(Schedule.user_id == user.id).count() >= MAX_PER_USER:
        raise HTTPException(status_code=400, detail=f"You can have up to {MAX_PER_USER} schedules")
    if not db.query(Device).filter(Device.id == body.device_id, Device.user_id == user.id).first():
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    default_name = _validate_task(body)
    stored = dict(body.params or {})
    if body.grants:
        analysis = await run_in_threadpool(
            schedule_permissions.analyse, db, user, body.device_id, body.command, body.action_id, body.params
        )
        approved = schedule_permissions.approved_categories(analysis, body.grants)
        if approved:
            stored[schedule_permissions.GRANTS_KEY] = approved
    now = datetime.utcnow()
    nxt = compute_next_run(body.kind, body.time, body.days, body.date, body.tz_offset_minutes, now)
    if nxt is None:
        raise HTTPException(status_code=400, detail="That time has already passed. Pick a time in the future.")
    s = Schedule(
        user_id=user.id,
        device_id=body.device_id,
        name=(body.name.strip() or default_name),
        command=body.command.strip(),
        action_id=body.action_id,
        params_json=json.dumps(stored),
        kind=body.kind,
        run_time=body.time,
        run_date=body.date if body.kind == "once" else None,
        days=",".join(str(d) for d in sorted(set(body.days))) if body.kind == "weekly" else "",
        tz_offset_minutes=body.tz_offset_minutes,
        enabled=1 if body.enabled else 0,
        next_run_at=nxt,
    )
    db.add(s)
    db.commit()
    db.refresh(s)
    return _out(s)


def _owned(db: Session, user: User, schedule_id: int) -> Schedule:
    s = db.query(Schedule).filter(Schedule.id == schedule_id, Schedule.user_id == user.id).first()
    if not s:
        raise HTTPException(status_code=404, detail="Schedule not found")
    return s


@router.patch("/{schedule_id}")
def update_schedule(
    schedule_id: int, body: SchedulePatch, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    s = _owned(db, user, schedule_id)
    if body.enabled is not None:
        if body.enabled:
            nxt = compute_next_run(
                s.kind, s.run_time, _days(s), s.run_date, s.tz_offset_minutes or 0, datetime.utcnow()
            )
            if nxt is None:
                raise HTTPException(
                    status_code=400, detail="That time has already passed. Create a new schedule instead."
                )
            s.next_run_at = nxt
        s.enabled = 1 if body.enabled else 0
    db.commit()
    db.refresh(s)
    return _out(s)


@router.delete("/{schedule_id}")
def delete_schedule(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    db.delete(_owned(db, user, schedule_id))
    db.commit()
    return {"message": "Schedule deleted"}


@router.post("/{schedule_id}/run")
async def run_now(schedule_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Runs the schedule's task right now (it still follows its normal timetable afterwards)."""
    s = _owned(db, user, schedule_id)
    s.last_run_at = datetime.utcnow()
    s.last_status = await _dispatch(db, s)
    db.commit()
    db.refresh(s)
    return _out(s)
