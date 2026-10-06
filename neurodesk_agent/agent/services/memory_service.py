"""
Simple local JSON-file based memory for the Python agent.
Stores recent commands and their results so the agent can recall context.
"""
import json
import os
import sys
from pathlib import Path
from datetime import datetime

if getattr(sys, "frozen", False):
    # Installed build: the install folder is read-only, keep memory per user.
    _MEMORY_FILE = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk" / "agent_memory.json"
    _MEMORY_FILE.parent.mkdir(parents=True, exist_ok=True)
else:
    _MEMORY_FILE = Path(__file__).parent.parent.parent / "agent_memory.json"


def _load() -> dict:
    if _MEMORY_FILE.exists():
        try:
            return json.loads(_MEMORY_FILE.read_text())
        except Exception:
            pass
    return {"commands": [], "habits": {}}


def _save(data: dict):
    _MEMORY_FILE.write_text(json.dumps(data, indent=2, default=str))


def record_command(command: str, status: str, output: str):
    data = _load()
    entry = {
        "command": command,
        "status": status,
        "output": output[:500],
        "timestamp": datetime.utcnow().isoformat(),
    }
    data["commands"] = [entry] + data["commands"][:99]  # keep last 100

    # Update habit frequency
    cmd_lower = command.lower()
    data["habits"][cmd_lower] = data["habits"].get(cmd_lower, 0) + 1
    _save(data)


def get_recent(limit: int = 10) -> list:
    return _load()["commands"][:limit]


def get_top_habits(n: int = 5) -> list:
    habits = _load()["habits"]
    return sorted(habits.items(), key=lambda x: x[1], reverse=True)[:n]
