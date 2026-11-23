"""What the PC looks like right now, as far as NeuroDesk knows: which apps are open, the active one,
the last folder / file / site. It is kept in memory for speed and saved to the database so a restart
does not forget it. It is updated from what finished tasks did, from the running-apps list, and from
anything the agent reports (`device.state`).

The planner is given a short summary of this, so "open the project" or "close it" can be understood
from what happened a moment ago.
"""

import json
import re
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, DeviceState

_cache: dict = {}
MAX_APPS = 12


def _iso() -> str:
    return datetime.utcnow().isoformat() + "Z"


def get_state(db: Session, device_id: int) -> dict:
    if device_id not in _cache:
        row = db.query(DeviceState).filter(DeviceState.device_id == device_id).first()
        try:
            _cache[device_id] = json.loads(row.data) if row and row.data else {}
        except Exception:
            _cache[device_id] = {}
    return json.loads(json.dumps(_cache[device_id]))  # a copy: callers cannot change the cache by accident


def merge_state(db: Session, device_id: int, patch: dict) -> dict:
    """Applies a patch (None removes a key) and saves it."""
    state = get_state(db, device_id)
    for key, value in (patch or {}).items():
        if value is None:
            state.pop(key, None)
        else:
            state[key] = value
    state["updated_at"] = _iso()
    _cache[device_id] = state
    row = db.query(DeviceState).filter(DeviceState.device_id == device_id).first()
    if row is None:
        row = DeviceState(device_id=device_id)
        db.add(row)
    row.data = json.dumps(state)
    row.updated_at = datetime.utcnow()
    db.commit()
    return get_state(db, device_id)


def forget(device_id: int) -> None:
    """Drops the in-memory copy (used by tests)."""
    _cache.pop(device_id, None)


def _remember_app(apps: list, name: str) -> list:
    apps = [a for a in apps if a.lower() != name.lower()]
    apps.append(name)
    return apps[-MAX_APPS:]


def apply_result(db: Session, command: Command, status: str, output: str = "") -> Optional[dict]:
    """Updates the state from a finished task. Only completed tasks change anything."""
    if status != "completed":
        return None
    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        return None
    tool, action, target = plan.get("tool"), plan.get("action"), str(plan.get("target") or "")
    state = get_state(db, command.device_id)
    patch: dict = {}

    if tool == "application" and action == "open" and plan.get("claude"):
        patch["open_applications"] = _remember_app(state.get("open_applications", []), "Claude")
        patch["active_application"] = "Claude"
        m = re.search(r"Opened Claude Code in (.+?)(?: with your prompt\.)?\s*$", output or "", re.M)
        if m:
            patch["claude_workspace"] = m.group(1).strip()
    elif tool == "application" and action == "open" and target:
        patch["open_applications"] = _remember_app(state.get("open_applications", []), target)
        patch["active_application"] = target
        opened = plan.get("open_path")
        if opened:  # something opened in VS Code
            m = re.search(r"Opened (.+?) in VS Code", output or "")
            where = m.group(1) if m else opened
            if re.search(r"\.[A-Za-z0-9]{1,8}$", opened):
                patch["open_file"] = where
            else:
                patch["workspace"] = where
    elif tool == "system" and action == "list_apps":
        # lines like  Process|Window title|PID  (the title may itself contain "|")
        apps = []
        for line in (output or "").splitlines():
            parts = line.strip().split("|")
            if len(parts) >= 3 and parts[-1].strip().isdigit():
                name = parts[0].strip()
                if name and name.lower() not in ("applicationframehost", "explorer") and name not in apps:
                    apps.append(name)
        patch["open_applications"] = apps[:MAX_APPS]
        if state.get("active_application") and state["active_application"] not in apps:
            patch["active_application"] = None
    elif tool == "browser" and action in ("open_url", "search", "open_profile"):
        patch["active_application"] = "browser"
        patch["open_applications"] = _remember_app(state.get("open_applications", []), "browser")
        if plan.get("browser"):  # opened (or searched) in a known browser profile: that is the one in use now
            patch["last_browser"] = plan["browser"]
            # the last-used profile is resolved on the PC; its output says which one it was
            m = re.search(r"\(([^()]+)\)", output or "")
            patch["last_browser_profile"] = plan.get("profile") or (m.group(1) if m else None)
            if plan.get("url"):
                patch["last_url"] = plan["url"]
        if action == "open_url" and target:
            patch["last_url"] = target
        elif action == "search" and (plan.get("search") or target):
            patch["last_search"] = plan.get("search") or target
    elif tool == "file" and action == "open" and plan.get("open_path"):
        opened = plan["open_path"]
        if re.search(r"\.[A-Za-z0-9]{1,8}$", opened) and "Opened the folder" not in (output or ""):
            patch["last_file"] = opened
        else:
            patch["last_folder"] = opened
            patch["open_applications"] = _remember_app(state.get("open_applications", []), "File Explorer")
            patch["active_application"] = "File Explorer"
    elif tool == "powershell" and plan.get("project_kind"):
        patch["terminal"] = {"running": True, "command": plan["project_kind"], "folder": plan.get("workspace")}
    elif tool == "file" and action == "open_folder" and target:
        patch["last_folder"] = target
        patch["open_applications"] = _remember_app(state.get("open_applications", []), "File Explorer")
    elif tool == "file" and action in ("send", "fetch") and target:
        patch["last_file"] = target.replace("\\", "/").rsplit("/", 1)[-1]

    return merge_state(db, command.device_id, patch) if patch else state


def format_state(state: dict) -> str:
    """One short paragraph for the planner. Empty when nothing is known."""
    bits = []
    if state.get("active_application"):
        bits.append(f"active app: {state['active_application']}")
    if state.get("open_applications"):
        bits.append("open apps: " + ", ".join(state["open_applications"]))
    if state.get("last_browser"):
        prof = state.get("last_browser_profile")
        bits.append(f"browser in use: {state['last_browser']}" + (f" (profile {prof})" if prof else ""))
    for key, label in (
        ("claude_workspace", "Claude Code folder"),
        ("workspace", "workspace"),
        ("active_window", "active window"),
        ("open_file", "open file"),
        ("last_folder", "last folder opened"),
        ("last_file", "last file sent"),
        ("last_url", "last site opened"),
        ("last_search", "last search"),
    ):
        if state.get(key):
            bits.append(f"{label}: {state[key]}")
    term = state.get("terminal")
    if isinstance(term, dict) and term.get("running"):
        bits.append("terminal running: " + str(term.get("command") or "yes"))
    return "; ".join(bits)
