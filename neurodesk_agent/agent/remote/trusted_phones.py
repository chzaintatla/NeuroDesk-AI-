"""Phones the person at this PC chose to trust ("always allow remote access from this phone").

The list lives only on this PC (%LOCALAPPDATA%\\NeuroDesk\\trusted_phones.json) and nothing in the network API can add to it:
an entry is made only after a Yes on this PC's own question. A phone is a random secret it made for itself (phone_id) together
with the account; the PC keeps only a hash. So a stolen account used from another phone is not trusted and is asked about as
usual. A trusted phone that is not used for TRUST_DAYS is forgotten and asked about again."""
import hashlib
import json
import os
import re
import threading
import time
from pathlib import Path
from typing import List

TRUST_SECONDS = 30 * 24 * 60 * 60
MAX_ENTRIES = 20
PHONE_ID = re.compile(r"^[A-Za-z0-9_-]{20,100}$")

_lock = threading.Lock()


def store_path() -> Path:
    base = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk"
    return base / "trusted_phones.json"


def valid(phone_id) -> bool:
    return isinstance(phone_id, str) and bool(PHONE_ID.match(phone_id))


def _key(requester: str, phone_id: str) -> str:
    return hashlib.sha256(f"{str(requester).strip().lower()}\n{phone_id}".encode()).hexdigest()


def _load() -> List[dict]:
    try:
        data = json.loads(store_path().read_text(encoding="utf-8"))
        return [e for e in data if isinstance(e, dict) and isinstance(e.get("key"), str)] if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def _save(entries: List[dict]) -> None:
    path = store_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(entries), encoding="utf-8")
        os.replace(tmp, path)
    except OSError:
        pass  # not being able to remember only means the PC asks again


def is_trusted(requester: str, phone_id: str) -> bool:
    """True when this account on this phone was trusted and used within TRUST_DAYS; a use renews it."""
    if not valid(phone_id):
        return False
    key, now = _key(requester, phone_id), time.time()
    with _lock:
        entries = _load()
        fresh = [e for e in entries if now - float(e.get("last_used", 0) or 0) < TRUST_SECONDS]
        found = next((e for e in fresh if e["key"] == key), None)
        if found is not None:
            found["last_used"] = now
        if found is not None or len(fresh) != len(entries):
            _save(fresh)
        return found is not None


def trust(requester: str, phone_id: str) -> bool:
    if not valid(phone_id):
        return False
    key, now = _key(requester, phone_id), time.time()
    with _lock:
        entries = [e for e in _load() if e["key"] != key]
        entries.append({"key": key, "requester": str(requester)[:120], "added": now, "last_used": now})
        _save(entries[-MAX_ENTRIES:])
    return True


def listing() -> List[dict]:
    """What Settings shows: who, since when, last used. The id is part of the hash, not the phone's secret."""
    with _lock:
        return [{"id": e["key"][:16], "requester": e.get("requester", ""), "added": e.get("added", 0), "last_used": e.get("last_used", 0)}
                for e in _load()]


def remove(entry_id: str) -> bool:
    with _lock:
        entries = _load()
        kept = [e for e in entries if e["key"][:16] != entry_id]
        _save(kept)
        return len(kept) != len(entries)


def clear() -> None:
    with _lock:
        _save([])
