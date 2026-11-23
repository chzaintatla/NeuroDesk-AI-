"""EmailCommandParser: turns "summarize yesterday's unread emails from google" (or a schedule request such as
"every weekday at 8am summarize unread emails") into a structured request. Pure text in, dict out: no database,
no network, so it is the same for the chat, the Mail screen and schedules.

What it does not do: guess. A missing or ambiguous essential detail comes back in `ask` so the caller asks the user.
"""

import re
from datetime import datetime
from typing import Optional

from app.services.email_chat import _FROM_NAME, natural_day

STRATEGIES = (
    "today",
    "yesterday",
    "previous_24h",
    "last_7_days",
    "previous_week",
    "current_week",
    "last_30_days",
    "previous_month",
    "current_month",
    "date",
    "custom",
)

_EMAIL_WORDS = r"(?:e-?mails?|inbox|mails?|messages)"
# a request about reading/summarising mail (the schedule words below turn it into a schedule request)
DIGEST_REQUEST = re.compile(
    rf"\b(?:summari[sz]e|summary|digest|recap|overview|what\s+(?:e-?mails?|happened)|what\s+did\s+i\s+(?:receive|get)|"
    rf"show|give\s+me|list|find|read|any)\b.*\b{_EMAIL_WORDS}\b|\b{_EMAIL_WORDS}\b.*\b(?:summary|summari[sz]e|digest)\b",
    re.I,
)
_PERIODS = [  # order matters: the most specific words first
    (r"\b(?:last|previous|past)\s+24\s*(?:hours|hrs|h)\b", "previous_24h"),
    (r"\b(?:last|past|previous)\s+30\s+days\b", "last_30_days"),
    (r"\b(?:last|past|previous)\s+7\s+days\b|\bpast\s+week\b", "last_7_days"),
    (r"\b(?:last|previous)\s+week\b", "previous_week"),
    (r"\bthis\s+week\b|\bweek\s+so\s+far\b|\breceived\s+this\s+week\b", "current_week"),
    (r"\b(?:last|previous)\s+month\b", "previous_month"),
    (r"\bthis\s+month\b|\bmonth\s+so\s+far\b", "current_month"),
]
_ADDRESS = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
_WEEKDAY_NAMES = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
_RANGE_SPLIT = re.compile(r"\s+(?:and|to|until|through|-|–)\s+", re.I)
_AMBIGUOUS = re.compile(r"\b(\d{1,2})[/.](\d{1,2})(?:[/.]\d{2,4})?\b")


def _dates_in_range(text: str, tz_minutes: int, now: Optional[datetime]) -> Optional[tuple]:
    m = re.search(
        r"\b(?:between|from)\s+(.+?)\s+(?:and|to|until|through|-|–)\s+(.+?)(?:\s*$|[?.!,]|\s+(?:in|on|for|from|please)\b)",
        text,
        re.I,
    )
    if not m:
        return None
    a, b = natural_day(m.group(1), tz_minutes, now), natural_day(m.group(2), tz_minutes, now)
    if a and b:
        return a, b
    return None


def _time_of(text: str) -> Optional[str]:
    m = re.search(r"\bat\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?(?!\d)", text, re.I)
    if not m:
        m = re.search(r"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", text, re.I)
    if not m:
        return None
    hh, mm, ap = int(m.group(1)), int(m.group(2) or 0), (m.group(3) or "").lower().replace(".", "")
    if ap == "pm" and hh < 12:
        hh += 12
    if ap == "am" and hh == 12:
        hh = 0
    if hh > 23 or mm > 59:
        return None
    return f"{hh:02d}:{mm:02d}"


def parse_schedule(text: str) -> Optional[dict]:
    """The recurrence in a request, or None when the text is not a schedule. `time` is None when it was not said."""
    t = text.lower()
    day_names = [i for i, d in enumerate(_WEEKDAY_NAMES) if re.search(rf"\bevery\s+{d}\b|\bon\s+{d}s\b|\b{d}s\b", t)]
    if re.search(r"\bfirst\s+day\s+of\s+(?:every|each)\s+month\b|\bevery\s+month\b|\bmonthly\b", t):
        found = {"frequency": "monthly", "day_of_month": 1}
    elif re.search(r"\bevery\s+weekday\b|\bweekdays\b|\bmonday\s+(?:to|through|-)\s+friday\b", t):
        found = {"frequency": "weekdays"}
    elif day_names and re.search(r"\bevery\b|\beach\b|\bweekly\b|\bon\s+\w+days\b", t):
        found = {"frequency": "weekly", "weekdays": day_names}
    elif re.search(r"\bevery\s+week\b|\bweekly\b", t):
        found = {"frequency": "weekly", "weekdays": [0]}
    elif re.search(
        r"\bevery\s+(?:day|morning|evening|night|afternoon)\b|\bdaily\b|\beach\s+(?:day|morning|evening|night)\b", t
    ):
        found = {"frequency": "daily"}
    elif re.search(r"\b(?:schedule|automatically|automate)\b", t) and _time_of(t):
        found = {"frequency": "daily"}
    else:
        return None
    found["time"] = _time_of(t)
    return found


def parse(text: str, tz_minutes: int = 0, now: Optional[datetime] = None) -> dict:
    t = text.strip()
    low = t.lower()
    out = {
        "period": None,
        "filters": {
            "unread": False,
            "important": False,
            "needs_response": False,
            "sender": "",
            "subject": "",
            "keyword": "",
            "label": "",
        },
        "account_hint": None,
        "all_accounts": False,
        "schedule": parse_schedule(t),
        "ask": None,
        "ask_options": [],
    }

    # ---- period
    period = None
    rng = _dates_in_range(t, tz_minutes, now)
    if rng:
        a, b = sorted(rng)
        period = {"strategy": "custom", "start": a, "end": b}
    if period is None:
        for pattern, strategy in _PERIODS:
            if re.search(pattern, low):
                period = {"strategy": strategy}
                break
    if period is None:
        amb = _AMBIGUOUS.search(low)
        if amb and int(amb.group(1)) <= 12 and int(amb.group(2)) <= 12 and amb.group(1) != amb.group(2):
            out["ask"] = (
                f"Did you mean {amb.group(1)}/{amb.group(2)} as day/month or month/day? Please write the date out, for example 13 November."
            )
        elif re.search(r"\byesterday\b", low) and not re.search(r"day\s+before\s+yesterday", low):
            period = {"strategy": "yesterday"}
        else:
            day = re.search(r"\b(\d{4}-\d{2}-\d{2})\b", low)
            day = day.group(1) if day else natural_day(low, tz_minutes, now)
            if day:
                period = {"strategy": "date", "start": day, "end": day}
            elif re.search(r"\btoday(?:'s)?\b|\bthis\s+(?:morning|afternoon)\b", low):
                period = {"strategy": "today"}
    out["period"] = period

    # ---- filters
    f = out["filters"]
    f["unread"] = bool(re.search(r"\bunread\b|\bnot\s+(?:yet\s+)?read\b", low))
    f["important"] = bool(re.search(r"\bimportant\b|\bpriority\b|\burgent\b", low))
    f["needs_response"] = bool(
        re.search(
            r"need(?:s)?\s+(?:my\s+)?(?:response|reply|answer)|waiting\s+for\s+(?:my\s+)?(?:reply|response)|awaiting\s+(?:my\s+)?(?:reply|response)|(?:require|requiring)s?\s+(?:a\s+)?(?:response|reply)",
            low,
        )
    )
    m = re.search(
        r"(?:containing|with|about|matching)?\s*[\"“']?([\w-]+(?:\s[\w-]+)?)[\"”']?\s+in\s+(?:the\s+)?subject", low
    )
    if m:
        f["subject"] = re.sub(r"^(?:containing|with|about|matching|the|emails?)\s+", "", m.group(1).strip())
    m = re.search(
        r"\bsubject\s+(?:line\s+)?(?:contains?|containing|has|is|matches)\s+[\"“']?([\w -]{2,40}?)[\"”']?(?:$|[?.!,]| and )",
        low,
    )
    if m and not f["subject"]:
        f["subject"] = m.group(1).strip()
    lab = re.search(
        r"\b(?:in|under)\s+(?:the\s+)?[\"']?([\w][\w /-]{1,40}?)[\"']?\s+(?:label|folder)\b|\b(?:label|folder)\s+[\"']?([\w][\w /-]{1,40}?)[\"']?(?=\s*(?:$|[,.]|\bemails?\b|\bmail\b))",
        t,
        re.I,
    )
    if lab:
        out["filters"]["label"] = (lab.group(1) or lab.group(2)).strip()
    sender = _FROM_NAME.search(t)
    who = sender.group(1).strip().strip('"') if sender else ""
    if who and (
        natural_day(who, tz_minutes, now)
        or re.match(r"\d", who)
        or who.lower()
        in (
            "my",
            "the",
            "all",
            "inbox",
            "yesterday",
            "today",
            "gmail",
            "outlook",
            "hotmail",
            "last",
            "this",
            "every",
            "each",
            "me",
        )
    ):
        who = ""
    if who and re.match(r"(?:my|the)\b", who, re.I):
        who = ""
    f["sender"] = who
    m = re.search(
        r"\b(?:related\s+to|regarding|concerning|containing|matching|that\s+mention|mentioning)\s+[\"“']?([\w -]{2,40}?)[\"”']?(?:\s+in\s+the\s+subject|\s+(?:for|in|on|from)\b|$|[?.!,])",
        low,
    )
    if m and not f["subject"]:
        f["keyword"] = m.group(1).strip()
    if not f["keyword"] and not f["subject"]:
        m = re.search(r"\babout\s+(?!today|yesterday|this|last|my\b)([\w-]+(?:\s[\w-]+)?)", low)
        if m and not period:
            f["keyword"] = m.group(1).strip()

    # ---- account
    addr = _ADDRESS.search(t)
    if addr:
        out["account_hint"] = addr.group(0).lower()
    elif re.search(
        r"\ball\s+(?:of\s+)?(?:my\s+)?(?:connected\s+)?(?:e-?mail\s+)?accounts\b|\bevery\s+account\b|\bboth\s+accounts\b",
        low,
    ):
        out["all_accounts"] = True
    else:
        m = re.search(
            r"\b(?:my\s+)?(work|personal|office|home|school|business)\s+(?:gmail|e-?mail|account|inbox)\b", low
        )
        if m:
            out["account_hint"] = m.group(1)
    return out


def summary_type_of(filters: dict) -> str:
    return (
        "needs_response"
        if filters.get("needs_response")
        else "unread"
        if filters.get("unread")
        else "important"
        if filters.get("important")
        else "all"
    )
