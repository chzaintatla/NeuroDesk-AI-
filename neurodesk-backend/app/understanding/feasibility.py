"""CommandFeasibilityService: is this request something NeuroDesk can do right now, on this PC?

It answers from what is registered and what is live, never from what the model thinks could theoretically be done:
the tool must be in the registry, its required inputs present, the PC connected, the session unlocked, a named app
actually installed. The result is one of the six Outcome values plus the reason and alternatives that are real.
"""

import re
from dataclasses import dataclass, field
from typing import List, Optional

from app.tools import registry
from app.understanding import capabilities
from app.understanding.schema import Outcome

# names people ask for that have a known install name, so "chrome is not installed" is a fact and not a guess
_MAJOR = {
    "chrome": r"chrome",
    "google chrome": r"chrome",
    "edge": r"edge",
    "firefox": r"firefox",
    "brave": r"brave",
    "vscode": r"visual studio code|vs code|vscode",
    "vs code": r"visual studio code|vs code|vscode",
    "visual studio code": r"visual studio code",
    "spotify": r"spotify",
    "discord": r"discord",
    "slack": r"slack",
    "zoom": r"zoom",
    "teams": r"teams",
    "steam": r"steam",
    "telegram": r"telegram",
    "whatsapp": r"whatsapp",
    "word": r"\bword\b",
    "excel": r"excel",
    "powerpoint": r"powerpoint",
    "outlook": r"outlook",
}
_BROWSERS = ("chrome", "edge", "firefox", "brave", "opera")
_NEEDS_SCREEN_PREFIX = ("app.open", "app.close", "window.", "screenshot.", "browser.", "vscode.open", "claude.open")


@dataclass
class Feasibility:
    outcome: Outcome = Outcome.SUPPORTED
    reason: str = ""
    code: str = ""
    queueable: bool = False  # TEMPORARILY_UNAVAILABLE, but the existing task queue will hold it
    alternatives: List[str] = field(default_factory=list)  # real, installed or registered things to offer instead
    evidence: List[str] = field(default_factory=list)  # what was checked: ("registry", "live:online", ...)


def _installed_matches(installed: List[str], pattern: str) -> List[str]:
    rx = re.compile(pattern, re.I)
    return [n for n in installed if rx.search(n)]


def check(tool: Optional[str], arguments: Optional[dict], ctx, app_name: Optional[str] = None) -> Feasibility:
    f = Feasibility()
    if tool is None:
        return f
    t = registry.get(tool)
    f.evidence.append("registry")
    if t is None:
        return Feasibility(
            Outcome.UNSUPPORTED, f"There is no tool called {tool}.", "UNKNOWN_TOOL", evidence=["registry"]
        )
    missing = [k for k in t.required() if k not in (arguments or {})]
    if missing:
        return Feasibility(
            Outcome.MISSING_INPUT,
            "Missing: " + ", ".join(t.params[k].lstrip("*") for k in missing),
            "MISSING_ARGUMENT",
            evidence=f.evidence,
        )

    if ctx is not None and ctx.device_id is not None:
        if ctx.online is False:
            f.evidence.append("live:offline")
            return Feasibility(
                Outcome.TEMPORARILY_UNAVAILABLE,
                "Your PC is offline, so nothing can run on it right now.",
                "DEVICE_OFFLINE",
                queueable=True,
                evidence=f.evidence,
            )
        f.evidence.append("live:online")
        if ctx.locked and tool.startswith(_NEEDS_SCREEN_PREFIX):
            f.evidence.append("live:locked")
            return Feasibility(
                Outcome.TEMPORARILY_UNAVAILABLE,
                "The PC is locked, and this needs an unlocked Windows session.",
                "SESSION_LOCKED",
                queueable=True,
                evidence=f.evidence,
            )

    name = (app_name or "").strip().lower()
    if tool == "app.open" and name and ctx is not None and ctx.app_list_known and name in _MAJOR:
        f.evidence.append("live:app_list")
        if not _installed_matches(ctx.installed, _MAJOR[name]):
            alts = []
            if name in _BROWSERS or name in ("google chrome",):
                alts = _installed_matches(ctx.installed, "|".join(_BROWSERS))[:3]
            return Feasibility(
                Outcome.UNSUPPORTED,
                f"{app_name} is not in this PC's app list.",
                "APP_NOT_FOUND",
                alternatives=alts,
                evidence=f.evidence,
            )
    return f


def capability_ok(ids: List[str]) -> List[str]:
    """Only the ids that are registered right now."""
    return [i for i in ids if capabilities.exists(i)]
