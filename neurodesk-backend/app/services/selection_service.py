"""Selection Manager: when a task needs a choice the user has not made (which browser, which browser profile,
which PC), ask once in the chat, wait for the answer, and carry on with the same task.

A choice is resolved, in order, from: what the request itself says -> what is in use right now on the PC
(the browser/profile opened a moment ago in this conversation) -> the user's saved default -> the only option
there is -> asking. Saying "always ..." (or "remember") with the answer saves it as the default, so the
question is not asked again; defaults can also be set and cleared from /preferences.

A pending question is a Command in status "clarification_needed" whose plan holds the selection and the
tool calls waiting on it. The phone shows its options as buttons (the same `clarification` event it already
handles) and a tap sends the option back as the next message of the conversation.
"""

import json
import re
from difflib import SequenceMatcher
from typing import List, Optional, Tuple

from sqlalchemy.orm import Session

from app.api import quick_actions as q
from app.database.models import Command, Device, InstalledApplication, UserPreference

BROWSER_LABEL = {"chrome": "Google Chrome", "edge": "Microsoft Edge", "firefox": "Firefox", "brave": "Brave"}
_INSTALLED_HINT = {"chrome": "google chrome", "edge": "microsoft edge", "firefox": "firefox", "brave": "brave"}
# "Default" is also a real profile name, so only "make it (my) default" / "as default" count as saving one.
_REMEMBER = re.compile(
    r"\b(always|remember|from now on|every time|each time|(?:make|set)\s+(?:it|this|that)?\s*(?:my\s+|the\s+)?default|as\s+(?:my\s+|the\s+)?default)\b",
    re.I,
)
PENDING_STATUS = "clarification_needed"

# Preference keys the apps may read and set (see app/api/preferences.py).
PREF_KEYS = {
    "preferred_browser",
    "preferred_device",
    "auto_screenshot",
    "preferred_terminal",
    "preferred_dev_environment",
    "permission_notify_other_devices",
    "permission_notifications",
    "learn_habits",
    "remote_auto_approve",
}
PROFILE_PREF = "preferred_profile:"  # + browser key


# ------------------------------------------------------------------ preferences


def get_pref(db: Session, user_id: int, key: str) -> Optional[str]:
    row = db.query(UserPreference).filter(UserPreference.user_id == user_id, UserPreference.pref_key == key).first()
    return row.pref_value if row and row.pref_value not in (None, "") else None


def set_pref(db: Session, user_id: int, key: str, value: Optional[str]) -> None:
    row = db.query(UserPreference).filter(UserPreference.user_id == user_id, UserPreference.pref_key == key).first()
    if value in (None, ""):
        if row:
            db.delete(row)
    elif row:
        row.pref_value = str(value)[:200]
    else:
        db.add(UserPreference(user_id=user_id, pref_key=key, pref_value=str(value)[:200]))
    db.commit()


def all_prefs(db: Session, user_id: int) -> dict:
    return {r.pref_key: r.pref_value for r in db.query(UserPreference).filter(UserPreference.user_id == user_id).all()}


# ------------------------------------------------------------------ what the PC has


def installed_browsers(db: Session, device_id: int) -> List[str]:
    """Browsers the PC reported as installed. Empty when the PC has not reported its apps yet."""
    names = [
        (a.name or "").lower()
        for a in db.query(InstalledApplication).filter(InstalledApplication.device_id == device_id).all()
    ]
    return [k for k, hint in _INSTALLED_HINT.items() if any(hint in n for n in names)]


def cached_profiles(state: dict, browser: str) -> Optional[List[dict]]:
    profiles = (state.get("browser_profiles") or {}).get(browser)
    return profiles if isinstance(profiles, list) else None


def parse_profiles(output: str) -> List[dict]:
    """Lines from browser.list_profiles: folder|display name|account email."""
    out = []
    for line in (output or "").splitlines():
        parts = line.strip().split("|")
        if len(parts) >= 2 and parts[0].strip() and q._PROFILE_OK.fullmatch(parts[0].strip()):
            folder, name = parts[0].strip(), parts[1].strip() or parts[0].strip()
            email = parts[2].strip() if len(parts) > 2 else ""
            if not any(p["dir"] == folder for p in out):
                out.append({"dir": folder, "name": name, "email": email})
    return out[:12]


def _profile_label(p: dict) -> str:
    return p["name"] + (f" ({p['email']})" if p.get("email") else "")


# ------------------------------------------------------------------ resolving a browser call


def chat_used_browser(db: Session, conv) -> bool:
    """True when an earlier task in this conversation already used a browser (the user chose it in this chat)."""
    if conv is None:
        return False
    from app.database.models import Command

    return (
        db.query(Command.id)
        .filter(Command.conversation_id == conv.id, Command.execution_plan.like('%"browser": "%'))
        .first()
        is not None
    )


def resolve_browser(
    db: Session, user_id: int, device_id: int, state: dict, args: dict, in_chat: bool = True
) -> Tuple[dict, Optional[dict]]:
    """Fills in `browser` and `profile` for a browser tool call. Returns (arguments, None) when everything is
    known, or (arguments so far, selection) when the user must choose, where selection is
    {"kind": "browser"|"profile", "question", "options": [{"label", "value"}]} or {"kind": "discover_profiles"}."""
    args = dict(args)
    browser = str(args.get("browser") or "").lower()
    browser = {"google chrome": "chrome", "microsoft edge": "edge", "mozilla firefox": "firefox"}.get(browser, browser)
    if browser not in q._BROWSERS:
        browser = ""
        # a NEW chat asks which browser (and profile) again; only a follow-up in the same chat, or a default the user
        # saved with "always", is reused
        last = state.get("last_browser") if in_chat else None
        pref = get_pref(db, user_id, "preferred_browser")
        if last in q._BROWSERS:
            browser = last  # the browser in use in this session
        elif pref in q._BROWSERS:
            browser = pref  # the user's default
        else:
            found = installed_browsers(db, device_id)
            if len(found) == 1:
                browser = found[0]
            else:
                options = found or list(q._BROWSERS)
                return args, {
                    "kind": "browser",
                    "question": "Which browser should I use?"
                    + ("" if found else " (I could not read the PC's app list, so these are the usual ones.)"),
                    "options": [{"label": BROWSER_LABEL[k], "value": k} for k in options],
                }
    args["browser"] = browser

    profile = str(args.get("profile") or "").strip()
    profiles = cached_profiles(state, browser)
    if profile and profile != q.LAST_PROFILE:
        match = _match_profile(profile, profiles or [])
        args["profile"] = match["dir"] if match else profile
        return args, None
    if in_chat and browser == state.get("last_browser") and state.get("last_browser_profile"):
        args["profile"] = state["last_browser_profile"]
        return args, None
    pref = get_pref(db, user_id, PROFILE_PREF + browser)
    if pref:
        args["profile"] = pref
        return args, None
    if profiles is None:
        return args, {"kind": "discover_profiles", "browser": browser}
    if len(profiles) <= 1:
        args["profile"] = profiles[0]["dir"] if profiles else q.LAST_PROFILE
        return args, None
    return args, {
        "kind": "profile",
        "question": f"Which {BROWSER_LABEL[browser]} profile should I use?",
        "options": [{"label": _profile_label(p), "value": p["dir"]} for p in profiles],
        "browser": browser,
    }


def _match_profile(text: str, profiles: List[dict]) -> Optional[dict]:
    t = text.strip().lower()
    for p in profiles:
        if t in (p["dir"].lower(), p["name"].lower(), (p.get("email") or "").lower()):
            return p
    return None


# ------------------------------------------------------------------ which PC


def pick_device(db: Session, user_id: int, online_ids: List[int]) -> Tuple[Optional[int], Optional[dict]]:
    devices = db.query(Device).filter(Device.user_id == user_id, Device.revoked_at.is_(None)).order_by(Device.id).all()
    if not devices:
        return None, None
    pref = get_pref(db, user_id, "preferred_device")
    if pref and pref.isdigit() and any(d.id == int(pref) for d in devices):
        return int(pref), None
    online = [d for d in devices if d.id in online_ids]
    if len(online) == 1:
        return online[0].id, None
    if not online and len(devices) == 1:
        return devices[0].id, None  # offline: the task waits for it
    pool = online or devices
    return None, {
        "kind": "device",
        "question": "Which PC should I use?",
        "options": [
            {
                "label": f"{d.device_name or 'PC'} ({'connected' if d.id in online_ids else 'offline'})",
                "value": str(d.id),
            }
            for d in pool
        ],
    }


# ------------------------------------------------------------------ the pending question and its answer


def pending_for(db: Session, conversation_id: int) -> Optional[Command]:
    """The newest open selection question in this conversation, if the last thing NeuroDesk did was ask one."""
    c = (
        db.query(Command)
        .filter(Command.conversation_id == conversation_id, Command.status == PENDING_STATUS)
        .order_by(Command.id.desc())
        .first()
    )
    if not c:
        return None
    try:
        plan = json.loads(c.execution_plan or "{}")
    except Exception:
        return None
    return c if plan.get("type") == "selection" else None


_ORDINALS = {
    "first": 0,
    "1": 0,
    "one": 0,
    "second": 1,
    "2": 1,
    "two": 1,
    "third": 2,
    "3": 2,
    "three": 2,
    "fourth": 3,
    "4": 3,
    "four": 3,
}
_STRIP = re.compile(
    r"\b(use|the|my|please|always|remember|profile|browser|pc|computer|device|one|this|that|it|from now on|every time|each time|ok|okay|go with|choose|select|pick|(?:make|set)\s+(?:it\s+)?(?:as\s+)?(?:my\s+)?default|as\s+(?:my\s+)?default)\b",
    re.I,
)


def match_option(text: str, options: List[dict]) -> Optional[dict]:
    """The option the user's reply means: its label or value, a word of it ("Personal", "chrome"),
    or its position ("the second one")."""
    raw = " ".join((text or "").lower().split()).strip(" .!?")
    if not raw or len(raw) > 120:
        return None
    for o in options:
        if raw in (o["label"].lower(), str(o["value"]).lower()):
            return o
    core = " ".join(_STRIP.sub(" ", raw).split())
    m = re.fullmatch(r"(?:the\s+)?(first|second|third|fourth|1|2|3|4|one|two|three|four)(?:\s+one)?", core or raw)
    if m and _ORDINALS[m.group(1)] < len(options):
        return options[_ORDINALS[m.group(1)]]
    if not core:
        return None
    hits = [
        o
        for o in options
        if core == str(o["value"]).lower() or core in o["label"].lower() or o["label"].lower().split(" (")[0] in core
    ]
    if len(hits) == 1:
        return hits[0]
    best, score = None, 0.0
    for o in options:
        s = SequenceMatcher(None, core, o["label"].lower().split(" (")[0]).ratio()
        if s > score:
            best, score = o, s
    return best if score >= 0.8 else None


def wants_remembered(text: str) -> bool:
    return bool(_REMEMBER.search(text or ""))
