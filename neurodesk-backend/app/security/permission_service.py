"""Permission Engine: maps a planned tool call to a resource category, scores its
risk, looks up the user's standing policy for that category, and decides whether
the command may proceed, must be asked about, or is denied outright.

Pipeline: Authentication -> Permission -> Risk Analysis -> Execution -> Audit Log.
"""

import re
from datetime import datetime, timedelta
from sqlalchemy.orm import Session

from app.database.models import Permission, PermissionRequest, AuditLog, Command

CATEGORIES = ["files", "applications", "browser", "email", "terminal", "system"]

VALID_MODES = {"ask_every_time", "always_allow", "deny"}
# Allow for this session: "always allow" that lapses on its own (ALLOW_SESSION).
SESSION_LENGTH = timedelta(hours=8)
REQUEST_TTL = timedelta(
    minutes=15
)  # the default: an approval question not answered by then expires; the task is cancelled

# The riskier the action, the less time a question stays open, and the less time an approval stays usable.
# (A forgotten question about shutting the PC down should not be answerable half an hour later.)
EXPIRY_BY_RISK = {
    "safe": timedelta(minutes=30),
    "sensitive": timedelta(minutes=15),
    "dangerous": timedelta(minutes=10),
    "critical": timedelta(minutes=5),
}
# After approval a task may wait for the PC (offline, locked) for up to 10 minutes; a critical one only 5.
APPROVAL_VALID_FOR = {"critical": timedelta(minutes=5)}
APPROVAL_VALID_DEFAULT = timedelta(minutes=10)


def expiry_for(risk: str) -> timedelta:
    return EXPIRY_BY_RISK.get((risk or "").lower(), REQUEST_TTL)


def approval_valid_for(risk: str) -> timedelta:
    return APPROVAL_VALID_FOR.get((risk or "").lower(), APPROVAL_VALID_DEFAULT)


# Sensible defaults for a freshly-installed device: file/browser/email/terminal/system
# access is opt-in (ask), while opening/closing known applications is low-risk.
DEFAULT_MODES = {
    "files": "ask_every_time",
    "applications": "always_allow",
    "browser": "ask_every_time",
    "email": "ask_every_time",
    "terminal": "ask_every_time",
    "system": "ask_every_time",
}

_TOOL_TO_CATEGORY = {
    "file": "files",
    "application": "applications",
    "media": "applications",
    "browser": "browser",
    "email": "email",
    "powershell": "terminal",
    "terminal": "terminal",  # terminal sessions, software installs, services (app/services/terminal_chat.py)
    "general": "terminal",
    "system": "system",
    "gui": "system",  # raw keyboard/mouse control — same category as other device-level actions
}

_DESTRUCTIVE_PATTERN = re.compile(
    r"(Remove-Item|del\s|rd\s+/s|format\s|diskpart|shutdown|restart|reboot|reg\s+delete|Clear-|wipe|rmdir)",
    re.IGNORECASE,
)

# Four risk levels instead of Allow/Deny alone:
#   safe      — read-only / reversible, no real downside if wrong
#   sensitive — touches private data or changes state, but recoverable
#   dangerous — destructive or hard to reverse (delete, send, install)
#   critical  — affects the whole machine (shutdown, security settings) or
#               matched a destructive-command pattern; ALWAYS asks, even
#               under an "always_allow" policy (see evaluate() below).
RISK_LEVELS = ("safe", "sensitive", "dangerous", "critical")

# action -> risk, per category. Anything not listed falls back to the
# category's own default in _CATEGORY_DEFAULT_RISK.
_ACTION_RISK = {
    "files": {
        "read": "safe",
        "search": "safe",
        "list": "safe",
        "open": "safe",
        "create": "sensitive",
        "move": "sensitive",
        "rename": "sensitive",
        "copy": "sensitive",
        "delete": "dangerous",
    },
    "applications": {
        "open": "safe",
        "close": "safe",
        "list": "safe",
        "focus": "safe",
        "status": "safe",
        "install": "dangerous",
        "uninstall": "dangerous",
    },
    "browser": {
        "open": "safe",
        "search": "safe",
        "back": "safe",
        "close": "safe",
        "list": "safe",
        "window": "safe",
        "close_window": "sensitive",
        "click": "sensitive",
        "type": "sensitive",
        "select": "sensitive",
        "form": "sensitive",
        "login": "sensitive",
        "download": "sensitive",
    },
    "email": {
        "read": "sensitive",
        "search": "sensitive",
        "summarize": "sensitive",
        "open": "sensitive",
        "send": "dangerous",
        "compose": "sensitive",
    },
    "terminal": {
        "read": "safe",
        "list": "safe",
        "session": "safe",
        "run": "sensitive",
        "execute": "sensitive",
        "install": "dangerous",
        "uninstall": "dangerous",
        "service": "dangerous",
        "elevate": "dangerous",
    },
    "system": {
        "info": "safe",
        "processes": "safe",
        "kill": "dangerous",
        "shutdown": "critical",
        "restart": "critical",
        "power": "critical",
    },
}

_CATEGORY_DEFAULT_RISK = {
    "files": "sensitive",
    "applications": "safe",
    "browser": "sensitive",
    "email": "sensitive",
    "terminal": "sensitive",
    "system": "sensitive",
}


# Categories the user approved at the moment they created the schedule that is running now (set by app/api/schedules.py around the
# dispatch, so the task is not left "waiting for approval" with nobody at the phone). "Never allow" still wins over it.
import contextvars

SCHEDULED_GRANTS: "contextvars.ContextVar[frozenset]" = contextvars.ContextVar("scheduled_grants", default=frozenset())


def category_for_plan(plan: dict) -> str:
    tool = (plan or {}).get("tool", "general")
    return _TOOL_TO_CATEGORY.get(tool, "terminal")


def risk_for_plan(plan: dict, category: str) -> str:
    """Four-level risk score (safe/sensitive/dangerous/critical). Kept separate
    from the LLM so a compromised or hallucinating plan still gets checked
    against something deterministic — the plan's own claims (action, even
    requires_confirmation) are a starting point, not the final word."""
    plan = plan or {}

    # A destructive command pattern always wins, regardless of what the plan
    # or its "action" field claims.
    ps = plan.get("powershell_command", "") or ""
    if plan.get("requires_confirmation") or _DESTRUCTIVE_PATTERN.search(ps):
        return "critical"

    action = (plan.get("action") or "").lower()
    by_action = _ACTION_RISK.get(category, {})
    risk = by_action.get(action, _CATEGORY_DEFAULT_RISK.get(category, "sensitive"))
    # A tool from the registry carries its own risk; the higher of the two counts.
    floor = plan.get("registry_risk")
    if floor in RISK_LEVELS and RISK_LEVELS.index(floor) > RISK_LEVELS.index(risk):
        risk = floor
    return risk


def get_mode(db: Session, user_id: int, category: str) -> str:
    row = db.query(Permission).filter(Permission.user_id == user_id, Permission.category == category).first()
    if row:
        if getattr(row, "expires_at", None) and row.expires_at < datetime.utcnow():
            return DEFAULT_MODES.get(category, "ask_every_time")  # an "allow for this session" that has lapsed
        return row.mode
    return DEFAULT_MODES.get(category, "ask_every_time")


def set_mode(db: Session, user_id: int, category: str, mode: str, expires_at: datetime = None) -> Permission:
    if category not in CATEGORIES:
        raise ValueError(f"Unknown permission category: {category}")
    if mode not in VALID_MODES:
        raise ValueError(f"Unknown permission mode: {mode}")
    row = db.query(Permission).filter(Permission.user_id == user_id, Permission.category == category).first()
    if row:
        row.mode = mode
        row.updated_at = datetime.utcnow()
        row.expires_at = expires_at
    else:
        row = Permission(user_id=user_id, category=category, mode=mode, expires_at=expires_at)
        db.add(row)
    db.commit()
    db.refresh(row)
    return row


def log_audit(
    db: Session,
    user_id: int,
    action: str,
    result: str = None,
    category: str = None,
    command_id: int = None,
    device_id: int = None,
    detail: str = None,
) -> AuditLog:
    entry = AuditLog(
        user_id=user_id,
        action=action,
        result=result,
        category=category,
        command_id=command_id,
        device_id=device_id,
        detail=detail,
    )
    db.add(entry)
    db.commit()
    return entry


def policy_decision(db: Session, user_id: int, plan: dict) -> tuple:
    """What the user's policy says about this plan, with no side effects: ("allow"|"ask"|"deny", category,
    risk, mode). evaluate() acts on it; the execution guard asks it again just before a task is sent."""
    category = category_for_plan(plan)
    risk = risk_for_plan(plan, category)
    mode = get_mode(db, user_id, category)
    if plan.get("chained_from_allowed") and mode != "deny":
        return "allow", category, risk, mode
    if mode == "deny":
        return "deny", category, risk, mode
    if category in SCHEDULED_GRANTS.get():
        return (
            "allow",
            category,
            risk,
            mode,
        )  # approved for this schedule when it was created (even a critical or ask-first one)
    # "ask_first": things like installing software always get a question, whatever the category's policy
    if mode == "always_allow" and risk != "critical" and not plan.get("ask_first"):
        return "allow", category, risk, mode
    # ask_every_time, or always_allow escalated by a critical-risk plan
    return "ask", category, risk, mode


def evaluate(db: Session, user_id: int, plan: dict, command: Command) -> dict:
    """Decide what should happen to `command` given the user's permission policy.

    Returns {"decision": "allow"|"ask"|"deny", "category": str, "risk": str,
    "request": PermissionRequest | None}.
    """
    decision, category, risk, mode = policy_decision(db, user_id, plan)

    if decision == "allow":
        detail = (
            f"follow-up of an allowed task risk={risk}"
            if plan.get("chained_from_allowed")
            else f"policy=always_allow risk={risk}"
        )
        log_audit(
            db, user_id, "permission_check", result="allowed", category=category, command_id=command.id, detail=detail
        )
        return {"decision": "allow", "category": category, "risk": risk, "request": None}

    if decision == "deny":
        log_audit(
            db,
            user_id,
            "permission_check",
            result="denied",
            category=category,
            command_id=command.id,
            detail=f"policy=deny risk={risk}",
        )
        return {"decision": "deny", "category": category, "risk": risk, "request": None}

    request = PermissionRequest(
        user_id=user_id,
        command_id=command.id,
        category=category,
        risk_level=risk,
        reason=f"{plan.get('tool', 'general')}.{plan.get('action', 'execute')} on {plan.get('target', '')}",
        expires_at=datetime.utcnow() + expiry_for(risk),
    )
    db.add(request)
    log_audit(
        db,
        user_id,
        "permission_check",
        result="asked",
        category=category,
        command_id=command.id,
        detail=f"policy={mode} risk={risk}",
    )
    db.commit()
    db.refresh(request)
    return {"decision": "ask", "category": category, "risk": risk, "request": request}
