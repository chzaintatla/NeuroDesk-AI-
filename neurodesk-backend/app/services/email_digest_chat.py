"""The chat side of email summaries: understands the request, asks only for what is missing, then runs the shared
pipeline (app/services/email_digest.py) and puts the result in this conversation.

Typed here, e.g.:
  "summarize yesterday's emails"                  -> runs (asks which account only if several are connected)
  "show unread emails from google this week"      -> filters + period
  "every weekday at 8am summarize unread emails"  -> creates an Email Summary schedule that delivers into this chat
Questions are saved as chat messages with buttons; the answer continues exactly what was asked.
"""

import json
import re
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, Conversation, EmailAccount, Message, User, UserPreference
from app.services import browser_mail, email_digest as dg, email_digest_parser as parser
from app.services.email_chat import _finish, _last_meta, _say, _start, tz_offset

CHOICE = "digest_choice"
_PERIOD_OPTIONS = ["Today", "Yesterday", "Last 7 days", "This week", "Last week"]
_ORDINAL = {"first": 0, "1": 0, "second": 1, "2": 1, "third": 2, "3": 2, "fourth": 3, "4": 3}


def _tz(db: Session, user_id: int) -> tuple:
    row = (
        db.query(UserPreference).filter(UserPreference.user_id == user_id, UserPreference.pref_key == "tz_name").first()
    )
    return (row.pref_value if row else None), tz_offset(db, user_id)


def _spec_from(req: dict, account_ids: list, tz_name, tz_off: int) -> dict:
    p = req["parsed"]
    period = p["period"] or {"strategy": "last_7_days"}
    f = dict(p["filters"])
    return {
        "account_ids": account_ids,
        "strategy": period["strategy"],
        "start": period.get("start"),
        "end": period.get("end"),
        "filters": f,
        "tz_name": tz_name,
        "tz_offset": tz_off,
        "format": "detailed",
        "name": "Email summary",
    }


async def _ask(db, user, device_id, conv, text: str, what: str, labels: list, choices: list, req: dict) -> Command:
    return await _say(
        db,
        user,
        device_id,
        conv,
        text,
        meta={"kind": CHOICE},
        options=labels,
        plan={"type": CHOICE, "tool": "email", "action": "ask", "what": what, "choices": choices, "next": req},
    )


def _last_digest_request(db: Session, conv: Conversation) -> Optional[dict]:
    """What the previous summary in this chat used (account, period, filters), so follow-ups do not repeat it."""
    _msg, meta = _last_meta(db, conv, "email_summary")
    if not meta or not meta.get("digest"):
        return None
    from app.database.models import EmailDigestExecution

    ex = db.get(EmailDigestExecution, meta.get("execution_id"))
    try:
        return json.loads(ex.request_json) if ex else None
    except ValueError:
        return None


async def maybe_handle(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Conversation, source: str
) -> Optional[Command]:
    """Entry for answers to our questions and for schedule requests. None: not ours."""
    pending = (
        db.query(Command)
        .filter(Command.conversation_id == conv.id, Command.status == "clarification_needed")
        .order_by(Command.id.desc())
        .first()
    )
    if pending is not None:
        try:
            plan = json.loads(pending.execution_plan or "{}")
        except ValueError:
            plan = {}
        if plan.get("type") == CHOICE:
            return await _answer(db, user, device_id, text, conv, source, pending, plan)
    t = text.strip()
    if (
        parser.parse_schedule(t)
        and (parser.DIGEST_REQUEST.search(t) or re.search(r"\b(?:e-?mails?|inbox)\b", t, re.I))
        and re.search(r"\b(?:summari[sz]e|summary|digest|recap|overview|report|send\s+me|give\s+me)\b", t, re.I)
        and db.query(EmailAccount).filter(EmailAccount.user_id == user.id).first() is not None
    ):
        return await schedule_request(db, user, device_id, t, conv, source)
    return None


async def _answer(db, user, device_id, text, conv, source, pending: Command, plan: dict) -> Optional[Command]:
    req, what, choices = plan.get("next") or {}, plan.get("what"), plan.get("choices") or []
    picked = None
    if what == "account":
        n = browser_mail.option_id(text)
        if n in choices:
            picked = n
        else:
            m = re.match(r"^\s*(?:the\s+)?(first|second|third|fourth|1|2|3|4)\b", text, re.I)
            if m and _ORDINAL[m.group(1).lower()] < len(choices):
                picked = choices[_ORDINAL[m.group(1).lower()]]
            elif re.search(r"\ball\b", text, re.I):
                picked = "all"
            else:
                for a in db.query(EmailAccount).filter(EmailAccount.user_id == user.id, EmailAccount.id.in_(choices)):
                    if a.email.lower() in text.lower():
                        picked = a.id
        if picked is None:
            pending.status = "cancelled"
            db.commit()
            return None
        req["account_ids"] = choices if picked == "all" else [picked]
    elif what == "period":
        p = parser.parse(text, tz_offset(db, user.id))
        if not p["period"]:
            pending.status = "cancelled"
            db.commit()
            return None
        req["parsed"]["period"] = p["period"]
        if p["ask"]:
            pending.status = "cancelled"
            db.commit()
            return await _say(db, user, device_id, conv, p["ask"])
    elif what == "time":
        tm = parser._time_of(text if re.search(r"\bat\b|am|pm|:", text, re.I) else f"at {text}")
        if not tm:
            pending.status = "cancelled"
            db.commit()
            return None
        req["parsed"]["schedule"]["time"] = tm
    else:
        return None
    pending.status = "completed"
    db.commit()
    return await _continue(db, user, device_id, conv, req, source)


async def _continue(db, user, device_id, conv, req: dict, source: str) -> Command:
    """Runs (or schedules) a parsed request, asking for the next missing essential detail if there is one."""
    parsed = req["parsed"]
    if parsed.get("ask"):
        return await _say(db, user, device_id, conv, parsed["ask"])
    tz_name, tz_off = _tz(db, user.id)
    # period: ask when neither a period nor a filter was given; filters alone default to the last 7 days (and say so)
    if not parsed["period"]:
        prev = _last_digest_request(db, conv)
        f = parsed["filters"]
        if prev and any(f.values()):
            parsed["period"] = {"strategy": prev["strategy"], "start": prev.get("start"), "end": prev.get("end")}
        elif any(f.values()):
            parsed["period"] = {"strategy": "last_7_days"}
            req["defaulted_period"] = True  # no period was given: say which one was used
        else:
            return await _ask(
                db, user, device_id, conv, "Which period should I summarise?", "period", _PERIOD_OPTIONS, [], req
            )
    sched = parsed.get("schedule")
    if sched and not sched.get("time"):
        return await _ask(
            db,
            user,
            device_id,
            conv,
            "What time should I send it? For example 8:00 AM or 21:00.",
            "time",
            ["8:00 AM", "12:00 PM", "6:00 PM", "9:00 PM"],
            [],
            req,
        )
    # account
    ids = req.get("account_ids")
    if not ids:
        prev = _last_digest_request(db, conv)
        try:
            found = dg.resolve_accounts(db, user.id, None, parsed["account_hint"], parsed["all_accounts"])
        except dg.DigestError as exc:
            return await _say(db, user, device_id, conv, exc.message)
        if not found and prev and prev.get("account_ids") and not parsed["account_hint"]:
            found = dg.resolve_accounts(db, user.id, prev["account_ids"])  # the account this chat already used
        if not found:
            mine = db.query(EmailAccount).filter(EmailAccount.user_id == user.id).order_by(EmailAccount.id).all()
            hint = f" (I could not match “{parsed['account_hint']}” to one of them)" if parsed["account_hint"] else ""
            return await _ask(
                db,
                user,
                device_id,
                conv,
                f"Which email account should I use?{hint}",
                "account",
                [f"#{a.id} · {a.email}" for a in mine] + ["All accounts"],
                [a.id for a in mine],
                req,
            )
        ids = [a.id for a in found]
        req["account_ids"] = ids
    if sched:
        return await _create_schedule(db, user, device_id, conv, req, ids, tz_name, tz_off)
    return await _run(db, user, device_id, conv, req, ids, tz_name, tz_off, source)


async def summarise(
    db: Session, user: User, device_id: Optional[int], conv: Conversation, text: str, source: str
) -> Command:
    """Replaces the old one-day Gmail summary in chat: any period, filters, accounts, threads, coverage report."""
    parsed = parser.parse(text, tz_offset(db, user.id))
    return await _continue(db, user, device_id, conv, {"parsed": parsed, "text": text}, source)


async def schedule_request(db, user, device_id, text, conv, source) -> Command:
    parsed = parser.parse(text, tz_offset(db, user.id))
    return await _continue(db, user, device_id, conv, {"parsed": parsed, "text": text}, source)


async def _run(db, user, device_id, conv, req, ids, tz_name, tz_off, source) -> Command:
    spec = _spec_from(req, ids, tz_name, tz_off)
    try:
        ex = dg.create_execution(db, user.id, spec, "chat", conv.id)
    except dg.DigestError as exc:
        return await _say(db, user, device_id, conv, exc.message)
    label = "Summarise your emails" + (
        f" ({dg.filters_text(spec['filters'])})" if dg.filters_text(spec["filters"]) else ""
    )
    command, card = await _start(
        db, user, device_id, conv, label, {"tool": "gmail", "action": "summarise", "execution_id": ex.id}, source
    )
    dg.audit(db, user.id, "email_digest_requested", f"execution {ex.id} accounts {ids} via chat")
    outcome = await dg.run_pipeline(db, user, ex, spec)
    command = await _finish(
        db,
        user,
        command,
        card,
        "failed" if outcome.status == "failed" else "completed",
        outcome.text,
        {**outcome.meta, "status": outcome.status},
    )
    msg = (
        db.query(Message)
        .filter(Message.command_id == command.id, Message.message_type == "result")
        .order_by(Message.id.desc())
        .first()
    )
    if msg is not None:
        ex.summary_message_id = msg.id
        db.commit()
    if outcome.status != "failed":
        await dg.emit(
            db, user.id, "completed", ex, summary_message_id=ex.summary_message_id, total_emails=ex.total_emails
        )
    return command


async def _create_schedule(db, user, device_id, conv, req, ids, tz_name, tz_off) -> Command:
    from app.api import email_digest as api  # the same validation as the Schedules screen
    from app.database.models import EmailDigestSchedule

    parsed = req["parsed"]
    sc, period = parsed["schedule"], parsed["period"]
    if period["strategy"] in ("date",):
        return await _say(
            db,
            user,
            device_id,
            conv,
            "A schedule needs a repeating period such as yesterday, last week or unread emails, not one fixed date.",
        )
    f = parsed["filters"]
    s = EmailDigestSchedule(user_id=user.id)
    data = {
        "name": f"{sc['frequency'].capitalize()} email summary {sc['time']}",
        "account_ids": ids,
        "summary_type": parser.summary_type_of(f),
        "filters": {k: f.get(k, "") for k in ("label", "sender", "subject", "keyword")},
        "date_strategy": period["strategy"],
        "custom_start": period.get("start"),
        "custom_end": period.get("end"),
        "frequency": sc["frequency"],
        "run_time": sc["time"],
        "weekdays": sc.get("weekdays", []),
        "day_of_month": sc.get("day_of_month", 1),
        "tz_name": tz_name,
        "tz_offset_minutes": tz_off,
        "destination_mode": "existing",
        "destination_conversation_id": conv.id,
        "summary_format": "detailed",
        "notify": True,
        "is_enabled": True,
    }
    try:
        api._validate(db, user, s, data)
        api._plan_next(s)
    except dg.DigestError as exc:
        db.rollback()
        return await _say(db, user, device_id, conv, f"I could not create that schedule: {exc.message}")
    db.add(s)
    db.commit()
    dg.audit(db, user.id, "email_schedule_created", f"schedule {s.id} via chat")
    out = api._sched_out(db, s)
    nxt = (
        datetime.fromisoformat(out["next_run_at"].rstrip("Z"))
        .replace(tzinfo=dg.timezone.utc)
        .astimezone(dg.tz_for(tz_name, tz_off))
        .strftime("%a %d %b, %H:%M")
    )
    text = (
        f"Scheduled: **{s.name}**. It will summarise {s.date_strategy.replace('_', ' ')}"
        f"{' (you did not name a period, so I used the last 7 days)' if req.get('defaulted_period') else ''} for {', '.join(out['accounts'])} "
        f"({dg.filters_text(parsed['filters']) or 'all emails'}) and post it in this chat.\n"
        f"Next run: {nxt} — {out['timezone']}. Manage it under Schedules → Email Summary."
    )
    return await _say(db, user, device_id, conv, text, meta={"kind": "email_schedule_created", "schedule_id": s.id})
