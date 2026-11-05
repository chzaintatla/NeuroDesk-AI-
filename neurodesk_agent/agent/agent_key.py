"""The per-install shared secret between the NeuroDesk apps and the agent.

Loopback + "no Origin" keeps web pages out, but any other program on this PC could still call the agent. So the
agent makes a random key the first time it starts, in a file only this Windows user can read, and every request
must carry it in the X-NeuroDesk-Key header. The desktop app reads the same file (agent.key).
"""
import hmac
import os
import secrets
from pathlib import Path

HEADER = "X-NeuroDesk-Key"
_FILE = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk" / "agent.key"
_cached = None


def key() -> str:
    """The key: NEURODESK_AGENT_KEY if set (tests), else the file, made on first use."""
    global _cached
    env = os.environ.get("NEURODESK_AGENT_KEY")
    if env:
        return env
    if _cached:
        return _cached
    try:
        value = _FILE.read_text(encoding="ascii").strip()
    except OSError:
        value = ""
    if len(value) < 32:
        value = secrets.token_hex(32)
        _FILE.parent.mkdir(parents=True, exist_ok=True)
        _FILE.write_text(value, encoding="ascii")
        # the file lives in the user's own profile folder, which other standard users cannot read
    _cached = value
    return value


def valid(given) -> bool:
    return bool(given) and hmac.compare_digest(str(given).encode(), key().encode())
