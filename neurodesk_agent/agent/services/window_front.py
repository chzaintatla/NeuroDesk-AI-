"""Whatever a task opens must end up on top of the screen.

Tasks from the phone are run by background processes (the desktop app, this agent, a hidden PowerShell). Windows does
not let those take the foreground, so the new app, browser tab or Explorer window opens *behind* the window in use and
only flashes on the taskbar. `follow(plan)` is called just before such a task runs: it remembers the windows that exist,
then watches for what the task opens and brings it to the front."""

import re
import threading
import time
from pathlib import Path

from agent.services import app_inventory as inv
from agent.services import stop_control

BROWSERS = {"chrome", "msedge", "firefox", "brave", "opera", "vivaldi"}
EDITORS = {"code", "cursor", "notepad"}  # open a file or folder in a window they already have: only its title changes
_OPEN_OPS = {
    "app_op": {"launch", "open_with"},
    "file_op": {"open"},
    "browser_op": {"launch", "new_tab", "navigate", "web_search", "focus_tab"},
    "dev_app": {"open_app", "open_folder"},
}
_OPENS_SCRIPT = re.compile(r"(?<![\w-])(Start-Process|Invoke-Item|saps|ii|start|explorer(\.exe)?)(?![\w-])", re.I)
_STARTED = re.compile(r"Start-Process\s+[\"']?([\w-]+)(?:\.exe)?[\"']?\s*(?:;|$)", re.I | re.M)


def opens_something(plan: dict) -> bool:
    kind = plan.get("agent_type")
    if kind in ("open_app", "browser_open"):
        return True
    if plan.get("op") in _OPEN_OPS.get(kind, ()):
        return True
    if _OPENS_SCRIPT.search(str(plan.get("powershell_command") or "")):
        return True
    return any(isinstance(s, dict) and opens_something(s) for s in plan.get("step_details") or [])


def follow(plan: dict, wait_s: float = 25.0) -> bool:
    """Call BEFORE the task runs. Returns at once; False when the task opens nothing."""
    if stop_control.is_stopped() or not opens_something(plan):
        return False
    script = str(plan.get("powershell_command") or "")
    web = plan.get("agent_type") in ("browser_open", "browser_op") or bool(re.search(r"https?://", script, re.I))
    # the program that should come forward if nothing visibly changes (it was open already)
    if web:
        expected = BROWSERS
    else:
        names = _STARTED.findall(script)
        if plan.get("agent_type") == "open_app":
            names.append(str(plan.get("target") or ""))
        expected = {re.sub(r"\.exe$|\s", "", n.lower()) for n in names} - {""}
    before = {w["hwnd"]: w["title"] for w in inv.app_windows()}
    retitles = BROWSERS if web else EDITORS
    threading.Thread(target=_watch, args=(before, retitles, expected, wait_s), daemon=True).start()
    return True


def _program(window: dict) -> str:
    exe = inv._exe_of(window["pid"])
    return Path(exe).stem.lower() if exe else ""


def _watch(seen: dict, retitles: set, expected: set, wait_s: float, settle_s: float = 4.0) -> None:
    start = time.time()
    end = start + wait_s
    raised = False
    while time.time() < end and not stop_control.is_stopped():
        time.sleep(0.5)
        wins = inv.app_windows()  # front-most first
        hits = [w for w in wins if w["hwnd"] not in seen] or [
            w for w in wins if w["title"] != seen[w["hwnd"]] and _program(w) in retitles
        ]
        if not hits and not raised and time.time() - start > 4:
            hits = [w for w in wins if _program(w) in expected]
        seen.update({w["hwnd"]: w["title"] for w in wins})
        if hits:
            time.sleep(0.4)  # let it finish drawing
            inv.bring_to_front(hits[0]["hwnd"])
            if not raised:  # a little longer: a splash screen is often followed by the real window
                raised, end = True, min(end, time.time() + settle_s)
