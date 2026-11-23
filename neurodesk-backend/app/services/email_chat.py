"""Email requests typed in the chat:

  "summarise yesterday's emails"            the whole local day, page by page, summary with numbered sources
  "read today's emails from ali"            same, only from that sender
  "which emails support that?"              the sources of the last summary
  "reply to the email about the project saying I'll send it Friday"
                                            finds that email among the last summary's sources (asks if several fit),
                                            drafts the reply, sends only if allowed (see email_agent policy)
  "send it"                                 sends the draft shown just before, in the original thread, and verifies it
  "switch email account"                    choose another account for this chat

Two ways to reach Gmail:
- Browser session (default): the Gmail accounts already open in the user's Chrome / Edge profiles, through the
  NeuroDesk extension in each profile (app/services/browser_mail.py). No Google Cloud setup. Work is done on the
  PC as an ordinary task, and the result comes back through `on_result`.
- Google sign-in (OAuth), if the server has Google credentials and the user connected an account: done here on
  the server (app/services/gmail_service.py).

Everything is saved in the conversation (requests, progress, choices, results with source ids), so it survives a
restart, shows on both apps, and follow-ups never need the account, the day, or the email repeated.
Anything that is not an email request returns None and goes on to the PC as usual.
"""

import json
import re
from datetime import datetime
from typing import Optional

from fastapi.concurrency import run_in_threadpool
from sqlalchemy.orm import Session

from app.database.models import (
    BrowserEmailSession,
    Command,
    Conversation,
    EmailAccount,
    Message,
    TaskExecution,
    User,
    UserPreference,
)
from app.services import browser_mail, conversation_service, email_agent, gmail_service
from app.services.event_service import emit_event
from app.websocket.manager import manager
from app.websocket.protocol import build_message

_EMAIL = r"(?:e-?mails?|inbox|mails?|gmail|messages)"
SUMMARY = re.compile(rf"\b(?:read|summari[sz]e|summary|check|show|list|what(?:'s| is| are)?|any)\b.*\b{_EMAIL}\b", re.I)
OPEN_ONLY = re.compile(rf"^\s*(?:please\s+)?(?:open|launch|go\s+to)\s+(?:my\s+)?{_EMAIL}\b", re.I)
SOURCES = re.compile(
    r"\b(?:which|what)\b.*\b(?:sources?|emails?)\b.*\b(?:support|behind|for|backs?|used)\b|\bshow\b.*\bsources?\b", re.I
)
REPLY = re.compile(
    r"^\s*(?:please\s+)?(?:reply|respond|answer)\s+(?:to\s+)?(?P<target>.+?)(?:\s*(?::|saying|that says|and say|telling (?:them|him|her)|with)\s+(?P<body>.+))?\s*$",
    re.I | re.S,
)
CONFIRM = re.compile(
    r"^\s*(?:yes[,.!]?\s*)?(?:send(?:\s+it)?|go\s+ahead(?:\s+and\s+send(?:\s+it)?)?|confirm|ok\s+send(?:\s+it)?)\s*[.!]*\s*$",
    re.I,
)
SWITCH = re.compile(
    r"\b(?:switch|change|use\s+(?:a\s+)?(?:different|another|other))\b.*\b(?:account|gmail|e-?mail)\b", re.I
)
_DATE = re.compile(r"\b(\d{4}-\d{2}-\d{2})\b")
_FROM = re.compile(r"\bfrom\s+([\w.@+-]+)", re.I)
OUTLOOK = re.compile(r"\b(?:outlook|hotmail)\b", re.I)
CHOICE = "email_account_choice"


# ================================================================ shared helpers


def tz_offset(db: Session, user_id: int) -> int:
    row = (
        db.query(UserPreference)
        .filter(UserPreference.user_id == user_id, UserPreference.pref_key == "tz_offset_minutes")
        .first()
    )
    try:
        return int(row.pref_value) if row else 0
    except (TypeError, ValueError):
        return 0


def remember_tz(db: Session, user_id: int, minutes: Optional[int]) -> None:
    if minutes is None or not -14 * 60 <= minutes <= 14 * 60:
        return
    row = (
        db.query(UserPreference)
        .filter(UserPreference.user_id == user_id, UserPreference.pref_key == "tz_offset_minutes")
        .first()
    )
    if row is None:
        db.add(UserPreference(user_id=user_id, pref_key="tz_offset_minutes", pref_value=str(minutes)))
    elif row.pref_value != str(minutes):
        row.pref_value = str(minutes)
    db.commit()


def _last_meta(db: Session, conv: Conversation, kind: str) -> tuple:
    """(message, meta) of the latest assistant message in this chat carrying meta.kind == kind."""
    for m in (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant", Message.meta.isnot(None))
        .order_by(Message.id.desc())
        .limit(60)
    ):
        try:
            meta = json.loads(m.meta)
        except ValueError:
            continue
        if meta.get("kind") == kind:
            return m, meta
    return None, None


def _oauth_account(db: Session, user: User) -> Optional[EmailAccount]:
    if not gmail_service.configured():
        return None
    return (
        db.query(EmailAccount)
        .filter(EmailAccount.user_id == user.id)
        .order_by(EmailAccount.connected_at.desc())
        .first()
    )


_NAME_STOP_RE = r"(?:on|today|yesterday|in|about|received|sent|and|please|dated|of|for|at|since|last|this|email|emails|mail|mails|inbox|gmail)"
# "from ali", "from Ali Khan", "from \"Ali Khan\"", "from ali@x.com": up to three words, stopping at date/filler words
_FROM_NAME = re.compile(
    r"\bfrom\s+(\"[^\"]{2,40}\"|[\w.@+-]+(?:\s+(?!" + _NAME_STOP_RE + r"\b)[A-Za-z][\w.-]*){0,2})", re.I
)
_MONTHS = {
    m: i for i, m in enumerate(["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"], 1)
}
_WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]


def natural_day(text: str, tz_minutes: int = 0, now: Optional[datetime] = None) -> Optional[str]:
    """A date written in words ("13 November", "november 13th", "13/11", "2 days ago", "last friday") as YYYY-MM-DD,
    in the user's own day (tz_minutes east of UTC). None when the text names no date."""
    from datetime import timedelta

    today = ((now or datetime.utcnow()) + timedelta(minutes=tz_minutes)).date()
    t = text.lower()
    m = re.search(r"\b(\d{1,3})\s+days?\s+ago\b", t)
    if m:
        return (today - timedelta(days=int(m.group(1)))).isoformat()
    if re.search(r"\bday\s+before\s+yesterday\b", t):
        return (today - timedelta(days=2)).isoformat()
    months = "|".join(_MONTHS)
    m = re.search(rf"\b(\d{{1,2}})(?:st|nd|rd|th)?\s+(?:of\s+)?({months})[a-z]*\.?(?:,?\s+(\d{{4}}))?\b", t) or None
    if m:
        day, mon, year = int(m.group(1)), _MONTHS[m.group(2)], m.group(3)
    else:
        m2 = re.search(rf"\b({months})[a-z]*\.?\s+(\d{{1,2}})(?:st|nd|rd|th)?(?:,?\s+(\d{{4}}))?\b", t)
        if m2:
            mon, day, year = _MONTHS[m2.group(1)], int(m2.group(2)), m2.group(3)
        else:
            m3 = re.search(r"\b(\d{1,2})[/.](\d{1,2})(?:[/.](\d{2,4}))?\b", t)
            if m3:
                day, mon, year = int(m3.group(1)), int(m3.group(2)), m3.group(3)
            else:
                m4 = re.search(r"\b(?:(last|this|on)\s+)?(" + "|".join(_WEEKDAYS) + r")\b", t)
                if m4:
                    back = (today.weekday() - _WEEKDAYS.index(m4.group(2))) % 7
                    return (today - timedelta(days=back or 7)).isoformat()
                return None
    try:
        y = int(year) + (2000 if year and len(year) == 2 else 0) if year else today.year
        d = datetime(y, mon, day).date()
        if not year and d > today:
            d = datetime(y - 1, mon, day).date()  # "13 December" in November means last year's
        return d.isoformat()
    except ValueError:
        return None


def _day_of(text: str, tz_minutes: int = 0) -> tuple:
    date = _DATE.search(text)
    day = date.group(1) if date else None
    if not day and re.search(r"\byesterday\b", text, re.I) and not re.search(r"day\s+before\s+yesterday", text, re.I):
        day = "yesterday"
    day = day or natural_day(text, tz_minutes) or "today"
    label_day = {"today": "today", "yesterday": "yesterday"}.get(day, f"on {day}")
    sender = _FROM_NAME.search(text)
    who = sender.group(1).strip() if sender else ""
    if who and (natural_day(who, tz_minutes) or re.match(r"\d", who)):
        who = ""  # "from 13 November" is a date, not a sender
    if who.lower() in ("gmail", "my", "the", "inbox", "yesterday", "today", "hotmail", "outlook"):
        who = ""
    return day, label_day, who


async def _start(
    db: Session, user: User, device_id: Optional[int], conv: Optional[Conversation], label: str, plan: dict, source: str
) -> tuple:
    """A task done on the server (Google sign-in mode)."""
    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=label,
        status="running",
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps(plan),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    db.add(TaskExecution(command_id=command.id, status="running"))
    db.commit()
    card = None
    if conv is not None:
        card = conversation_service.add_task_message(db, conv, command, source)
        await conversation_service.push_message(db, user.id, card, "running")
    await emit_event(db, command, "running", label)
    return command, card


async def _result_message(
    db: Session, user_id: int, command: Command, status: str, text: str, meta: Optional[dict] = None
) -> None:
    conv = (
        db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
        if command.conversation_id
        else None
    )
    if conv is None:
        return
    msg = conversation_service.add_message(
        db, conv, "assistant", text, "result", command.id, {"status": status, **(meta or {})}
    )
    await conversation_service.push_message(db, user_id, msg, status)
    card = db.query(Message).filter(Message.command_id == command.id, Message.message_type == "task").first()
    if card is not None:
        await conversation_service.push_message(db, user_id, card, status)  # the task card turns done/failed


async def _finish(
    db: Session, user: User, command: Command, card, status: str, text: str, meta: Optional[dict] = None
) -> Command:
    command.status = status
    execution = db.query(TaskExecution).filter(TaskExecution.command_id == command.id).first()
    if execution:
        execution.status, execution.result, execution.ended_at = status, text[:4000], datetime.utcnow()
    db.commit()
    await emit_event(db, command, status, text.splitlines()[0][:200] if text else status)
    await _result_message(db, user.id, command, status, text, meta)
    return command


async def _say(
    db: Session,
    user: User,
    device_id: Optional[int],
    conv: Optional[Conversation],
    text: str,
    meta: Optional[dict] = None,
    plan: Optional[dict] = None,
    options: Optional[list] = None,
) -> Command:
    """A question or short answer with no task behind it. With `options`, the apps show them as buttons."""
    command = Command(
        user_id=user.id,
        device_id=device_id,
        command=text[:200],
        status="clarification_needed",
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps(plan or {"tool": "email", "action": "ask"}),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    if conv is not None:
        msg = conversation_service.add_message(
            db,
            conv,
            "assistant",
            text,
            "text",
            command.id if options else None,
            {**(meta or {}), **({"options": options} if options else {})} or None,
        )
        await conversation_service.push_message(db, user.id, msg, command.status)
    if options:
        envelope = build_message(
            "clarification",
            {
                "command_id": command.id,
                "conversation_id": command.conversation_id,
                "intent": "email.account",
                "question": text.split("\n")[0],
                "options": options,
            },
            task_id=str(command.id),
        )
        from app.database.models import Device

        for d in db.query(Device).filter(Device.user_id == user.id).all():
            await manager.send_to_device(envelope, d.id)
    else:
        command.status = "completed"  # nothing is waiting on an answer
        db.commit()
    return command


# ================================================================ entry point


async def handle(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str
) -> Optional[Command]:
    if conv is None:
        return None

    # an answer to "Which email account?" carries on with what was asked before it
    answered = await _answer_choice(db, user, device_id, text, conv, source)
    if answered is not None:
        return answered

    from app.services import email_digest_chat  # here: it imports this module's helpers

    digest = await email_digest_chat.maybe_handle(
        db, user, device_id, text, conv, source
    )  # answers to its questions; "every day at 8 summarise..."
    if digest is not None:
        return digest

    if OUTLOOK.search(text) and SUMMARY.search(text):
        return await _say(
            db,
            user,
            device_id,
            conv,
            "Outlook is not supported any more. I can summarise the Gmail accounts you connected: say "
            '"summarise today\'s emails" or "summarise yesterday\'s unread emails".',
        )

    if SWITCH.search(text):
        browser_mail.clear(db, conv)
        return await _discover(db, user, device_id, conv, None, source)

    wants_summary = bool(SUMMARY.search(text)) and not OPEN_ONLY.match(text)
    reply = REPLY.match(text)
    confirm = bool(CONFIRM.match(text))
    sources = bool(SOURCES.search(text))
    draft_msg, draft = _last_meta(db, conv, "email_draft") if confirm else (None, None)
    _, summary = _last_meta(db, conv, "email_summary") if (reply or sources) else (None, None)

    if confirm and not (draft and not draft.get("sent")):
        return None  # "send it" about something else
    if sources and not summary and not wants_summary:
        return None
    if reply and not summary and not re.search(r"\b(?:e-?mail|mail|message)\b", text, re.I):
        return None
    if not (wants_summary or reply or confirm or sources):
        return None

    if sources and summary:
        lines = ["These are the emails behind the last summary:"]
        lines += [
            f'[{r["n"]}] {r["from"]} — "{r["subject"]}" — {r.get("unit", "message")} {r["id"]} — [open in Gmail]({r["link"]})'
            for r in summary["refs"]
        ]
        return await _say(db, user, device_id, conv, "\n".join(lines))

    tz = tz_offset(db, user.id)
    account = _oauth_account(db, user)
    if account is not None and not (summary or {}).get("session_id") and not (draft or {}).get("session_id"):
        if confirm:
            return await _oauth_send(db, user, device_id, conv, account, draft_msg, draft, source)
        if reply:
            return await _oauth_reply(
                db, user, device_id, conv, account, reply.group("target"), reply.group("body") or "", summary, source
            )
        return await email_digest_chat.summarise(
            db, user, device_id, conv, text, source
        )  # any period, filters, accounts; see email_digest.py

    if confirm:
        intent = {"kind": "send", "draft_message_id": draft_msg.id}
    elif reply:
        intent = {"kind": "reply", "target": reply.group("target"), "body": reply.group("body") or ""}
    else:
        day, label_day, who = _day_of(text, tz)
        intent = {"kind": "summary", "day": day, "label_day": label_day, "sender": who, "tz": tz}
    return await _browser_intent(db, user, device_id, conv, intent, source)


# ================================================================ browser-session mode


def _session_device(session: BrowserEmailSession, fallback: Optional[int]) -> Optional[int]:
    return session.device_id or fallback


async def _dispatch(
    db: Session,
    user: User,
    device_id: int,
    conv: Conversation,
    label: str,
    op: str,
    install_id: Optional[str],
    args: dict,
    purpose: dict,
    action: str,
    source: str,
    chained: bool = False,
) -> Command:
    """A browser-email step for the PC, through the same pipeline as every task (permission check, queue if
    the PC is offline, live progress, result saved in the chat)."""
    from app.services.dispatch_service import create_and_dispatch  # here: dispatch imports conversation services

    plan = {
        "agent_type": "browser_mail",
        "tool": "email",
        "action": action,
        "op": op,
        "install_id": install_id,
        "args": args,
        "purpose": purpose,
        "target": label,
    }
    if chained:
        plan["chained_from_allowed"] = True  # the user already approved this exact step in the chat
    return await create_and_dispatch(db, user, device_id, label, plan, source, conv.id)


async def _discover(
    db: Session, user: User, device_id: Optional[int], conv: Conversation, intent: Optional[dict], source: str
) -> Command:
    if device_id is None:
        return await _say(db, user, None, conv, "Which PC? Connect a PC with the NeuroDesk desktop app first.")
    return await _dispatch(
        db,
        user,
        device_id,
        conv,
        "Find the Gmail accounts open in your browsers",
        "discover",
        None,
        {},
        {"kind": "discover", "next": intent},
        "list",
        source,
    )


async def _browser_intent(
    db: Session,
    user: User,
    device_id: Optional[int],
    conv: Conversation,
    intent: dict,
    source: str,
    chained: bool = False,
) -> Command:
    kind = intent["kind"]
    if kind == "send":
        draft_msg = (
            db.query(Message)
            .filter(Message.id == intent["draft_message_id"], Message.conversation_id == conv.id)
            .first()
        )
        draft = json.loads(draft_msg.meta) if draft_msg and draft_msg.meta else None
        if not draft or draft.get("sent"):
            return await _say(db, user, device_id, conv, "There is no unsent reply waiting.")
        session = browser_mail.get(db, user.id, draft.get("session_id"))
        if session is None or session.status != "available":
            return await _unavailable(db, user, device_id, conv, session)
        return await _dispatch(
            db,
            user,
            _session_device(session, device_id),
            conv,
            f'Send the reply to "{draft["subject"]}"',
            "reply",
            session.install_id,
            {
                "account_index": session.account_index,
                "expected_email": session.email if session.verified else None,
                "thread_id": draft["thread_id"],
                "body": draft["body"],
            },
            {
                "kind": "send",
                "session_id": session.id,
                "draft_message_id": draft_msg.id,
                "marker": email_agent.sent_marker(session_id=session.id),
            },
            "send",
            source,
            chained=True,
        )

    if kind == "reply":
        _, summary = _last_meta(db, conv, "email_summary")
        refs = (summary or {}).get("refs") or []
        if not refs:
            return await _say(
                db,
                user,
                device_id,
                conv,
                'Which email? Ask me to summarise your emails first (for example "summarise today\'s emails"), then tell me which one to reply to.',
            )
        matches = email_agent.find_target(refs, intent["target"])
        if not matches:
            return await _say(
                db,
                user,
                device_id,
                conv,
                'I couldn\'t tell which email you mean. Say its number, e.g. "reply to [2] saying …".\n\n'
                + "\n".join(f'[{r["n"]}] {r["from"]} — "{r["subject"]}"' for r in refs),
            )
        if len(matches) > 1:
            return await _say(
                db,
                user,
                device_id,
                conv,
                "More than one email fits. Which one?\n\n"
                + "\n".join(f'[{r["n"]}] {r["from"]} — "{r["subject"]}"' for r in matches),
            )
        ref = matches[0]
        if not intent["body"].strip():
            return await _say(
                db, user, device_id, conv, f'What should the reply to [{ref["n"]}] "{ref["subject"]}" say?'
            )
        session = browser_mail.get(db, user.id, summary.get("session_id"))  # the account the email is in
        if session is None or session.status != "available":
            return await _unavailable(db, user, device_id, conv, session)
        return await _dispatch(
            db,
            user,
            _session_device(session, device_id),
            conv,
            f'Read "{ref["subject"]}" to draft a reply',
            "thread",
            session.install_id,
            {
                "account_index": session.account_index,
                "expected_email": session.email if session.verified else None,
                "thread_id": ref["thread_id"],
            },
            {"kind": "reply_draft", "session_id": session.id, "ref": ref, "instruction": intent["body"]},
            "read",
            source,
            chained,
        )

    # summary
    session = browser_mail.selected(db, conv)
    if session is None or session.status != "available":
        # no account chosen in this chat yet, or it was not open last time: look again (never switch silently)
        return await _discover(
            db, user, device_id if session is None else _session_device(session, device_id), conv, intent, source
        )
    start, end = gmail_service.day_range(intent["day"], intent.get("tz", 0))
    query = (
        gmail_service.range_query(start, end)
        + " -in:sent -in:chats"
        + (f" from:{intent['sender']}" if intent.get("sender") else "")
    )
    label = f"Summarise the emails received {intent['label_day']}" + (
        f" from {intent['sender']}" if intent.get("sender") else ""
    )
    return await _dispatch(
        db,
        user,
        _session_device(session, device_id),
        conv,
        label,
        "search",
        session.install_id,
        {
            "account_index": session.account_index,
            "expected_email": session.email if session.verified else None,
            "query": query,
            "max": 100,
        },
        {"kind": "summary", "session_id": session.id, **intent},
        "summarize",
        source,
        chained,
    )


async def _unavailable(db, user, device_id, conv, session) -> Command:
    if session is None:
        return await _say(
            db,
            user,
            device_id,
            conv,
            'That email account is not known any more. Say "switch email account" to choose one.',
        )
    return await _say(
        db,
        user,
        device_id,
        conv,
        f"The account {browser_mail.label(session)} is not available right now"
        + (f": {session.last_error}" if session.last_error else ".")
        + "\n\nOpen Gmail for it in that browser profile (with the NeuroDesk extension connected), then ask again. "
        'I won\'t switch to another account on my own; say "switch email account" if you want a different one.',
    )


async def _ask_account(
    db: Session, user: User, device_id: Optional[int], conv: Conversation, sessions: list, intent: Optional[dict]
) -> Command:
    labels = [browser_mail.label(s) for s in sessions]
    unverified = any(not s.verified for s in sessions)
    text = "Which email account should I use in this chat?" + (
        "\n\nAccounts marked unverified: Gmail did not show their address on the page, so check the browser and profile name."
        if unverified
        else ""
    )
    return await _say(
        db,
        user,
        device_id,
        conv,
        text,
        meta={"kind": CHOICE},
        options=labels,
        plan={"type": CHOICE, "tool": "email", "action": "ask", "choices": [s.id for s in sessions], "next": intent},
    )


async def _answer_choice(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Conversation, source: str
) -> Optional[Command]:
    pending = (
        db.query(Command)
        .filter(Command.conversation_id == conv.id, Command.status == "clarification_needed")
        .order_by(Command.id.desc())
        .first()
    )
    if pending is None:
        return None
    try:
        plan = json.loads(pending.execution_plan or "{}")
    except ValueError:
        return None
    if plan.get("type") != CHOICE:
        return None
    choices = plan.get("choices") or []
    picked = browser_mail.option_id(text)
    if picked is None:
        ordinal = re.match(r"^\s*(?:the\s+)?(first|second|third|fourth|1|2|3|4)\b", text, re.I)
        if ordinal:
            i = {"first": 0, "1": 0, "second": 1, "2": 1, "third": 2, "3": 2, "fourth": 3, "4": 3}[
                ordinal.group(1).lower()
            ]
            picked = choices[i] if i < len(choices) else None
    if picked not in choices:
        pending.status = "cancelled"  # not an answer: the question closes and the message is handled normally
        db.commit()
        return None
    session = browser_mail.get(db, user.id, picked)
    if session is None:
        return None
    pending.status = "completed"
    db.commit()
    browser_mail.select(db, conv, session)
    await emit_event(db, pending, "selection_made", f"Email account: {browser_mail.label(session)}")
    nxt = plan.get("next")
    if not nxt:
        return await _say(db, user, device_id, conv, f"OK, this chat now uses {browser_mail.label(session)}.")
    return await _browser_intent(db, user, session.device_id or device_id, conv, nxt, source, chained=True)


# ---------------------------------------------------------------- results from the PC


async def on_result(db: Session, command: Command, status: str, output: str) -> bool:
    """Called when a browser-email task finishes. Returns True if it was one (and the chat has been updated)."""
    try:
        plan = json.loads(command.execution_plan or "{}")
    except ValueError:
        return False
    if plan.get("agent_type") != "browser_mail" or status not in ("completed", "failed"):
        return False
    try:
        data = json.loads(output or "{}")
    except ValueError:
        data = {"ok": False, "error": (output or "No answer from the PC.")[:300]}
    if not isinstance(data, dict):
        data = {"ok": False, "error": "Unexpected answer from the PC."}
    purpose = plan.get("purpose") or {}
    user = db.query(User).filter(User.id == command.user_id).first()
    conv = (
        db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
        if command.conversation_id
        else None
    )
    session = browser_mail.get(db, command.user_id, purpose.get("session_id"))

    if not data.get("ok"):
        code = data.get("code") or "error"
        why = str(data.get("error") or "The browser could not do it.")[:500]
        if session is not None and code in ("session_unavailable", "account_changed", "not_loaded"):
            browser_mail.mark_unavailable(db, session, why)  # paused on this account; never moved to another one
            why += "\n\nReconnect it (open Gmail for that account in that profile, with the NeuroDesk extension connected), then ask again."
        if code == "agent_unavailable":
            why += "\n\nStart NeuroDesk on that PC (the desktop app starts the agent)."
        await _result_message(db, command.user_id, command, "failed", why, {"error_code": code})
        return True

    kind = purpose.get("kind")
    if kind == "discover":
        sessions = browser_mail.upsert_discovered(db, command.user_id, command.device_id, data.get("profiles") or [])
        profiles = data.get("profiles") or []
        if conv is None or user is None:
            await _result_message(
                db,
                command.user_id,
                command,
                "completed",
                f"Found {len(sessions)} Gmail account(s) open in your browsers.",
            )
            return True
        await _result_message(db, command.user_id, command, "completed", _discovery_text(sessions, profiles))
        intent = purpose.get("next")
        current = browser_mail.selected(db, conv)
        if current is not None and current.status == "available" and intent:
            await _browser_intent(db, user, command.device_id, conv, intent, "mobile", chained=True)
        elif current is not None and intent:
            await _unavailable(db, user, command.device_id, conv, current)
        elif len(sessions) == 1 and all(s.verified for s in sessions) and intent:
            browser_mail.select(
                db, conv, sessions[0]
            )  # exactly one account, and Gmail confirmed which: nothing to guess
            await _browser_intent(db, user, command.device_id, conv, intent, "mobile", chained=True)
        elif sessions:
            await _ask_account(db, user, command.device_id, conv, sessions, intent)
        return True

    if kind == "summary":
        idx = session.account_index if session else 0
        rows = data.get("messages") or []
        messages = [
            {
                "id": r.get("thread_id") or "",
                "thread_id": r.get("thread_id") or "",
                "from": f"{r.get('from_name') or ''} <{r.get('from_email') or ''}>".strip(),
                "from_address": (r.get("from_email") or "").lower(),
                "subject": r.get("subject") or "(no subject)",
                "received_at": (r.get("received_at") or "").replace(".000Z", "Z").rstrip("Z") + "Z"
                if r.get("received_at")
                else None,
                "snippet": r.get("snippet") or "",
                "body": "",
                "link": f"https://mail.google.com/mail/u/{idx}/#all/{r.get('thread_id')}",
            }
            for r in rows
            if isinstance(r, dict)
        ]
        who = browser_mail.label(session) if session else "the selected account"
        result = await run_in_threadpool(
            email_agent.summarize,
            messages,
            int(purpose.get("tz") or 0),
            bool(data.get("complete", True)),
            f"received {purpose.get('label_day', '')} in {who}",
        )
        refs = [{**r, "unit": "conversation", "session_id": session.id if session else None} for r in result["refs"]]
        note = (
            "\n\n_Gmail lists conversations: a conversation that got several emails that day counts once._"
            if messages
            else ""
        )
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            result["text"] + note,
            {
                "kind": "email_summary",
                "session_id": session.id if session else None,
                "day": purpose.get("day"),
                "complete": bool(data.get("complete", True)),
                "refs": refs,
            },
        )
        return True

    if kind == "reply_draft" and conv is not None and user is not None:
        ref = purpose.get("ref") or {}
        thread = data.get("messages") or []
        last = next(
            (m for m in reversed(thread) if (m.get("from_email") or "") != (session.email if session else "")),
            thread[-1] if thread else {},
        )
        original = {
            "from": f"{last.get('from_name', '')} <{last.get('from_email', '')}>",
            "subject": data.get("subject") or ref.get("subject", ""),
            "body": last.get("body", ""),
        }
        text = await run_in_threadpool(email_agent.draft_reply, original, purpose.get("instruction", ""))
        to = last.get("from_email") or ref.get("from_address") or ""
        allowed, why = email_agent.may_send_without_asking(
            db, command.user_id, to, session_id=session.id if session else None
        )
        draft = {
            "kind": "email_draft",
            "session_id": session.id if session else None,
            "thread_id": ref.get("thread_id"),
            "n": ref.get("n"),
            "subject": original["subject"],
            "to": to,
            "body": text,
            "sent": False,
        }
        if allowed:
            await _result_message(
                db,
                command.user_id,
                command,
                "completed",
                f"Draft ready for [{ref.get('n')}]; sending it under your automatic-reply rule.",
                draft,
            )
            draft_msg, _ = _last_meta(db, conv, "email_draft")
            await _browser_intent(
                db, user, command.device_id, conv, {"kind": "send", "draft_message_id": draft_msg.id}, "mobile"
            )
        else:
            preview = (
                f"Here is the reply to **[{ref.get('n')}] {original['subject']}** (to {to}):\n\n> "
                + text.replace("\n", "\n> ")
                + f"\n\n{why} Say **send it** to send, or tell me what to change."
            )
            await _result_message(db, command.user_id, command, "completed", preview, draft)
        return True

    if kind == "send":
        draft_msg = db.query(Message).filter(Message.id == purpose.get("draft_message_id")).first()
        if draft_msg is not None and draft_msg.meta:
            meta = json.loads(draft_msg.meta)
            meta["sent"] = True  # "send it" again must not send a second copy
            draft_msg.meta = json.dumps(meta)
            db.commit()
            draft = meta
        else:
            draft = {}
        verified = bool(data.get("verified"))
        idx = session.account_index if session else 0
        link = f"https://mail.google.com/mail/u/{idx}/#all/{data.get('thread_id') or draft.get('thread_id')}"
        check = (
            "It now shows in the conversation in Gmail."
            if verified
            else f"Send was clicked, but Gmail did not confirm it, so treat it as unconfirmed. {data.get('note') or ''}".strip()
        )
        text = (
            f'Sent the reply to {draft.get("to", "")} in the same conversation as [{draft.get("n")}] "{draft.get("subject", "")}". {check}\n\n'
            f"Conversation: {data.get('thread_id') or draft.get('thread_id')} — [open in Gmail]({link})"
            + (f" · Sent message: {data.get('message_id')}" if data.get("message_id") else "")
        )
        marker = purpose.get("marker") or email_agent.sent_marker(session_id=session.id if session else None)
        command.execution_plan = json.dumps({**plan, "sent_marker": marker, marker: True})  # counted by the daily limit
        db.commit()
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            text,
            {
                "kind": "email_sent",
                "session_id": session.id if session else None,
                "thread_id": data.get("thread_id"),
                "sent_id": data.get("message_id"),
                "verified": verified,
            },
        )
        return True
    return False


def _discovery_text(sessions: list, profiles: list) -> str:
    if not profiles:
        return (
            "No browser profile is connected to NeuroDesk on this PC.\n\n"
            "To connect one: install the NeuroDesk Browser Email extension in that Chrome or Edge profile, open it, and enter the "
            "pairing code from the desktop app (Settings → Browser email). Then open Gmail in that profile and ask again."
        )
    lines = [f"Connected browser profiles: {len(profiles)}. Gmail accounts open now: {len(sessions)}."]
    for p in profiles:
        name = f"{p.get('browser', 'Browser')} · {p.get('profile_label') or 'unnamed profile'}"
        if not p.get("connected"):
            lines.append(f"- {name}: not answering ({p.get('error') or 'disconnected'})")
        elif not p.get("accounts"):
            lines.append(f"- {name}: no Gmail tab open. Open mail.google.com in that profile.")
    if not sessions and profiles:
        lines.append("\nOpen Gmail in one of those profiles, then ask again.")
    return "\n".join(lines)


# ================================================================ Google sign-in (OAuth) mode


async def _oauth_summarise(db, user, device_id, conv, account, text, source, tz) -> Command:
    day, label_day, who = _day_of(text)
    extra = f"from:{who}" if who else ""
    label = f"Summarise the emails received {label_day}" + (f" from {who}" if who else "")
    command, card = await _start(
        db,
        user,
        device_id,
        conv,
        label,
        {"tool": "gmail", "action": "summarise", "day": day, "account": account.id},
        source,
    )
    try:
        start, end = gmail_service.day_range(day, tz)
        found = await run_in_threadpool(gmail_service.messages_between, db, account, start, end, extra)
        result = await run_in_threadpool(
            email_agent.summarize,
            found["messages"],
            tz,
            found["complete"],
            f"received {label_day} in {account.email}" + (f" from {who}" if who else ""),
        )
        meta = {
            "kind": "email_summary",
            "account": account.id,
            "day": day,
            "complete": found["complete"],
            "refs": result["refs"],
        }
        return await _finish(db, user, command, card, "completed", result["text"], meta)
    except gmail_service.GmailError as exc:
        return await _finish(db, user, command, card, "failed", exc.message)


async def _oauth_reply(db, user, device_id, conv, account, target, body, summary, source) -> Command:
    refs = summary["refs"] if summary else []
    if not refs:
        return await _say(
            db,
            user,
            device_id,
            conv,
            'Which email? Ask me to summarise your emails first (for example "summarise today\'s emails"), then tell me which one to reply to.',
        )
    matches = email_agent.find_target(refs, target)
    if not matches:
        return await _say(
            db,
            user,
            device_id,
            conv,
            'I couldn\'t tell which email you mean. Say its number, e.g. "reply to [2] saying …".\n\n'
            + "\n".join(f'[{r["n"]}] {r["from"]} — "{r["subject"]}"' for r in refs),
        )
    if len(matches) > 1:
        return await _say(
            db,
            user,
            device_id,
            conv,
            "More than one email fits. Which one?\n\n"
            + "\n".join(f'[{r["n"]}] {r["from"]} — "{r["subject"]}"' for r in matches),
        )
    if not body.strip():
        r = matches[0]
        return await _say(db, user, device_id, conv, f'What should the reply to [{r["n"]}] "{r["subject"]}" say?')
    ref = matches[0]
    command, card = await _start(
        db,
        user,
        device_id,
        conv,
        f'Reply to "{ref["subject"]}"',
        {"tool": "gmail", "action": "draft_reply", "message": ref["id"], "account": account.id},
        source,
    )
    try:
        original = await run_in_threadpool(gmail_service.get_message, db, account, ref["id"])
        text = await run_in_threadpool(email_agent.draft_reply, original, body)
        to = original.get("reply_to") or original["from"]
        allowed, why = email_agent.may_send_without_asking(db, user.id, to, account_id=account.id)
        draft = {
            "kind": "email_draft",
            "account": account.id,
            "message": ref["id"],
            "n": ref["n"],
            "subject": original["subject"],
            "to": to,
            "body": text,
            "sent": False,
        }
        if allowed:
            await _finish(
                db,
                user,
                command,
                card,
                "completed",
                f"Draft ready for [{ref['n']}]; sending it under your automatic-reply rule.",
                draft,
            )
            draft_msg, _ = _last_meta(db, conv, "email_draft")
            return await _oauth_send(db, user, device_id, conv, account, draft_msg, draft, source)
        preview = (
            f"Here is the reply to **[{ref['n']}] {original['subject']}** (to {to}):\n\n> "
            + text.replace("\n", "\n> ")
            + f"\n\n{why} Say **send it** to send, or tell me what to change."
        )
        return await _finish(db, user, command, card, "completed", preview, draft)
    except gmail_service.GmailError as exc:
        return await _finish(db, user, command, card, "failed", exc.message)


async def _oauth_send(db, user, device_id, conv, account, draft_msg, draft, source) -> Command:
    command, card = await _start(
        db,
        user,
        device_id,
        conv,
        f'Send the reply to "{draft["subject"]}"',
        {
            "tool": "gmail",
            "action": "send_reply",
            "sent_marker": email_agent.sent_marker(account_id=account.id),
            email_agent.sent_marker(account_id=account.id): True,
            "message": draft["message"],
        },
        source,
    )
    try:
        original = await run_in_threadpool(gmail_service.get_message, db, account, draft["message"])
        sent = await run_in_threadpool(gmail_service.send_reply, db, account, original, draft["body"])
    except gmail_service.GmailError as exc:
        return await _finish(db, user, command, card, "failed", f"Not sent: {exc.message}")
    if draft_msg is not None:
        meta = json.loads(draft_msg.meta)
        meta["sent"] = True
        draft_msg.meta = json.dumps(meta)
        db.commit()
    check = (
        "Gmail shows it in Sent."
        if sent["verified"]
        else "Gmail accepted it, but I could not confirm it in Sent yet, so treat it as unconfirmed."
    )
    text = (
        f'Sent the reply to {sent["to"]} in the same thread as [{draft["n"]}] "{draft["subject"]}". {check}\n\n'
        f"Sent message: {sent['id']} — [open in Gmail]({sent['link']}) · Original: message {draft['message']}"
    )
    meta = {
        "kind": "email_sent",
        "account": account.id,
        "sent_id": sent["id"],
        "thread_id": sent["thread_id"],
        "original": draft["message"],
        "verified": sent["verified"],
    }
    return await _finish(db, user, command, card, "completed", text, meta)
