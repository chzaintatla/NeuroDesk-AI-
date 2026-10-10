"""Bridge between the agent and the NeuroDesk browser extension (Chrome / Edge), one connection per browser profile.

How a profile is connected: the user installs the extension in that profile and enters the pairing code shown
in the desktop app (Settings → Browser email). The extension then keeps a WebSocket open to
ws://127.0.0.1:8002/ext. Only the extension can connect: the socket must come from a chrome-extension:// origin
(web pages cannot fake that header) and present the current pairing code.

What crosses the bridge: the list of open Gmail tabs (browser, the profile's label, the Gmail account index,
the address Gmail shows on the page if it shows one), and email data the user asked for (message lists, threads,
send results). Never cookies, storage, or tokens: the extension does not read them and has no permission to.
"""
import asyncio
import json
import os
import secrets
import uuid
from datetime import datetime
from pathlib import Path
from typing import Optional

_DIR = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk"
_CODE_FILE = _DIR / "browser_pair_code.txt"
REQUEST_TIMEOUT = 90  # reading a busy inbox page by page can take a while


def pair_code(renew: bool = False) -> str:
    """The code the extension must present. Shown in the desktop app; a new one disconnects nothing already paired
    in this run, but every later connection needs the new code."""
    if not renew and _CODE_FILE.exists():
        code = _CODE_FILE.read_text().strip()
        if code:
            return code
    code = "".join(secrets.choice("ABCDEFGHJKLMNPQRSTUVWXYZ23456789") for _ in range(8))
    _DIR.mkdir(parents=True, exist_ok=True)
    _CODE_FILE.write_text(code)
    return code


def origin_allowed(origin: Optional[str]) -> bool:
    return bool(origin) and origin.startswith("chrome-extension://")


class Connection:
    def __init__(self, ws, hello: dict):
        self.ws = ws
        self.install_id = str(hello.get("install_id") or uuid.uuid4())[:64]
        self.browser = str(hello.get("browser") or "Browser")[:40]
        self.profile_label = str(hello.get("profile_label") or "")[:60]
        self.profile_email = str(hello.get("profile_email") or "")[:120]  # the browser's own signed-in account, if any
        self.connected_at = datetime.utcnow()
        self.pending: dict = {}


class Bridge:
    def __init__(self):
        self.connections: dict = {}  # install_id -> Connection

    async def attach(self, ws, hello: dict) -> Connection:
        conn = Connection(ws, hello)
        old = self.connections.get(conn.install_id)
        if old is not None:
            for fut in old.pending.values():
                if not fut.done():
                    fut.set_exception(ConnectionError("The browser reconnected."))
        self.connections[conn.install_id] = conn
        return conn

    def detach(self, conn: Connection) -> None:
        if self.connections.get(conn.install_id) is conn:
            del self.connections[conn.install_id]
        for fut in conn.pending.values():
            if not fut.done():
                fut.set_exception(ConnectionError("The browser profile disconnected."))

    def on_message(self, conn: Connection, raw: str) -> None:
        try:
            msg = json.loads(raw)
        except ValueError:
            return
        fut = conn.pending.pop(msg.get("id"), None)
        if fut is not None and not fut.done():
            fut.set_result(msg)

    async def request(self, install_id: str, op: str, args: Optional[dict] = None, timeout: float = REQUEST_TIMEOUT) -> dict:
        conn = self.connections.get(install_id)
        if conn is None:
            return {"ok": False, "code": "session_unavailable",
                    "error": "That browser profile is not connected now. Open the browser with that profile (the NeuroDesk extension reconnects by itself)."}
        rid = uuid.uuid4().hex
        fut = asyncio.get_running_loop().create_future()
        conn.pending[rid] = fut
        try:
            await conn.ws.send_text(json.dumps({"id": rid, "op": op, "args": args or {}}))
            reply = await asyncio.wait_for(fut, timeout)
        except asyncio.TimeoutError:
            conn.pending.pop(rid, None)
            return {"ok": False, "code": "timeout", "error": "The browser did not answer in time."}
        except ConnectionError as exc:
            return {"ok": False, "code": "session_unavailable", "error": str(exc)}
        return reply.get("result") if isinstance(reply.get("result"), dict) else {"ok": False, "code": "error", "error": str(reply.get("error") or "No answer")}

    async def discover(self) -> dict:
        """Every connected profile and the Gmail tabs it has open, asked fresh from each extension."""
        profiles = []
        for conn in list(self.connections.values()):
            res = await self.request(conn.install_id, "list_gmail_tabs", timeout=15)
            profiles.append({
                "install_id": conn.install_id, "browser": conn.browser, "profile_label": conn.profile_label,
                "profile_email": conn.profile_email, "connected": res.get("ok", False),
                "accounts": [_clean_account(a) for a in (res.get("accounts") or []) if isinstance(a, dict)],
                "error": None if res.get("ok") else res.get("error"),
            })
        return {"ok": True, "profiles": profiles}


def _clean_account(a: dict) -> dict:
    """Only these fields leave the browser; anything else the extension might send is dropped."""
    email = str(a.get("email") or "")[:120]
    return {
        "account_index": int(a.get("account_index") or 0),
        "email": email or None,
        "verified": bool(a.get("verified")) and "@" in email,
        "tab_title": str(a.get("tab_title") or "")[:120],
        "signed_in": bool(a.get("signed_in", True)),
    }


bridge = Bridge()
