"""The agent's side of the connection.

The desktop app (which holds the PC's pairing credential) gets a session token from the server and hands it to /remote/start.
The agent opens the signalling socket itself, /ws/remote/{session_id}, carrying WebRTC setup, status and the fallback for
control events. Video and input normally go straight to the phone, encrypted.

/remote/* is behind the agent's loopback and key check like every other endpoint. None of it can approve a session."""
import asyncio
import json
import logging
import re
import time
from typing import Optional

from fastapi import APIRouter
from pydantic import BaseModel, Field

from agent.remote import security, session_manager, trusted_phones, video_streamer
from agent.remote.control_lock import control
from agent.remote.platform_adapter import RemoteError, get_adapter
from agent.remote.session_manager import RemoteSession
from agent.services import stop_control

log = logging.getLogger("neurodesk.remote.server")

SERVER_LOST_SECONDS = 120
OUTBOX = 300
FINAL_CLOSE = {4401: "expired", 4403: "revoked", 4404: "phone_disconnected", 4410: "phone_disconnected"}

router = APIRouter(prefix="/remote", tags=["Remote desktop"])


class RemoteLink:
    """One session and the socket that carries it, reconnecting until the session ends."""

    def __init__(self, backend_url: str, session_id: str, token: str, requester: str, code: str, expires_in: float, adapter=None, phone_id: str = ""):
        self.url = re.sub(r"^http", "ws", backend_url) + f"/ws/remote/{session_id}"
        self._token = token
        self._out: asyncio.Queue = asyncio.Queue()
        self._ice: list = []
        self.session = RemoteSession(session_id, requester, code, adapter or get_adapter(), self._queue, expires_in=expires_in, phone_id=phone_id)
        self._runner = asyncio.create_task(self._run())

    @property
    def running(self) -> bool:
        return not self._runner.done()

    def _queue(self, message: dict) -> None:
        if self._out.qsize() >= OUTBOX and message["type"] in ("connection_status", "cursor", "pong"):
            return  # offline: these are out of date anyway
        self._out.put_nowait(message)

    async def stop(self, reason: str) -> None:
        await self.session.end(reason)
        try:
            await asyncio.wait_for(asyncio.shield(self._runner), 6)
        except asyncio.TimeoutError:
            self._runner.cancel()

    async def _run(self) -> None:
        try:
            from websockets.asyncio.client import connect
            from websockets.exceptions import ConnectionClosed
        except ImportError:
            await self.session.end("error", "The agent is missing the 'websockets' package.")
            return
        started = None
        lost_at: Optional[float] = None
        delay = 0.5
        try:
            while not self.session.ended.is_set():
                try:
                    async with connect(self.url, max_size=256 * 1024, open_timeout=20, ping_interval=15, ping_timeout=30) as ws:
                        await ws.send(json.dumps({"type": "auth", "token": self._token}))
                        first = json.loads(await asyncio.wait_for(ws.recv(), 20))
                        if first.get("type") != "ready":
                            raise ValueError("the server did not accept the session")
                        self._ice = (first.get("data") or {}).get("ice_servers") or []
                        lost_at, delay = None, 0.5
                        if started is None:
                            started = asyncio.create_task(self.session.start())  # the question only once the server knows this session
                        else:
                            self.session.emit_status()
                        await self._pump(ws)
                except ConnectionClosed as exc:
                    code = exc.rcvd.code if exc.rcvd else None
                    if code in FINAL_CLOSE:
                        await self.session.end(FINAL_CLOSE[code])
                        break
                    log.info("signalling socket closed (%s); reconnecting", code)
                except (OSError, ValueError, asyncio.TimeoutError) as exc:
                    log.info("signalling connection failed: %s", exc)
                except Exception as exc:  # a proxy or handshake error: retry the same way
                    log.warning("signalling error: %s: %s", type(exc).__name__, exc)
                if self.session.ended.is_set():
                    break
                lost_at = lost_at or time.monotonic()
                if time.monotonic() - lost_at > SERVER_LOST_SECONDS:
                    await self.session.end("server_lost")
                    break
                try:
                    await asyncio.wait_for(self.session.ended.wait(), delay)
                except asyncio.TimeoutError:
                    delay = min(5.0, delay * 2)
        finally:
            if not self.session.ended.is_set():
                await self.session.end("agent_shutdown")
            self._token = ""

    async def _pump(self, ws) -> None:
        """Runs until the socket fails or the session ended and the last messages (session_end) went out."""
        async def write():
            while True:
                if self.session.ended.is_set() and self._out.empty():
                    return
                try:
                    message = await asyncio.wait_for(self._out.get(), 0.5)
                except asyncio.TimeoutError:
                    continue
                await ws.send(json.dumps(message))

        async def read():
            while True:
                raw = await ws.recv()
                try:
                    message = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(message, dict):
                    await self.handle(message)

        writer, reader = asyncio.create_task(write()), asyncio.create_task(read())
        try:
            done, _ = await asyncio.wait({writer, reader}, return_when=asyncio.FIRST_COMPLETED)
            if reader in done and self.session.ended.is_set() and not writer.done():
                await asyncio.wait({writer}, timeout=3)
            for task in done:
                task.result()
        finally:
            for task in (writer, reader):
                task.cancel()
            await asyncio.gather(writer, reader, return_exceptions=True)

    async def handle(self, message: dict) -> None:
        kind = message.get("type")
        data = message.get("data") if isinstance(message.get("data"), dict) else {}
        if kind == "offer":
            await self._answer(data)
        elif kind == "candidate":
            candidate, mid, line = data.get("candidate"), data.get("sdpMid"), data.get("sdpMLineIndex")
            if isinstance(candidate, str) and len(candidate) <= 1000:
                await self.session.video.add_candidate(candidate, mid, line if isinstance(line, int) else None)
        elif kind == "session_end":
            await self.session.end("revoked" if data.get("reason") == "revoked" else "phone_disconnected")
        elif kind == "peer":
            if data.get("connected"):
                self.session.emit_status()
        else:
            self.session.receive(message)

    async def _answer(self, data: dict) -> None:
        if self.session.state != "active":
            self.session.emit("webrtc_error", {"code": "not_active", "error": "The PC has not approved remote access."})
            return
        sdp = data.get("sdp")
        if not isinstance(sdp, str) or not sdp or len(sdp) > 32000:
            self.session.emit("webrtc_error", {"code": "bad_offer", "error": "The connection request is not valid."})
            return
        try:
            answer = await self.session.video.answer(sdp, data.get("ice_servers") or self._ice)
        except RemoteError as exc:
            self.session.emit("webrtc_error", {"code": exc.code, "error": exc.message})
            return
        self.session.emit("answer", {"sdp": answer, "offer_id": data.get("offer_id")})


_link: Optional[RemoteLink] = None


def busy() -> bool:
    """A session exists (waiting for approval or running)."""
    return bool(_link and _link.session.state != "ended")


class StartRequest(BaseModel):
    session_id: str = Field(pattern=r"^rd_[A-Za-z0-9_-]{16,64}$")
    backend_url: str = Field(max_length=300)
    token: str = Field(min_length=20, max_length=200)
    requester: str = Field("", max_length=200)
    code: str = Field(pattern=r"^\d{4,8}$")
    expires_in: float = Field(session_manager.MAX_SECONDS, gt=0)
    phone_id: str = Field("", pattern=r"^([A-Za-z0-9_-]{20,100})?$")  # which phone: lets a trusted one start without the question


class StopRequest(BaseModel):
    session_id: Optional[str] = None
    reason: str = "stopped_on_pc"


class TaskBegin(BaseModel):
    task_id: str = Field(max_length=64)
    label: str = Field("", max_length=300)


class TaskEnd(BaseModel):
    task_id: str = Field(max_length=64)
    error: Optional[str] = None


def _refuse(code: str, error: str) -> dict:
    return {"ok": False, "code": code, "error": error}


@router.post("/start")
async def start(req: StartRequest):
    """Starts asking. The answer says the question is being shown, not that access was given."""
    global _link
    if stop_control.is_stopped():
        return _refuse("stopped", "Emergency Stop is on.")
    if not video_streamer.AVAILABLE:
        return _refuse("unsupported", "Video streaming (aiortc) is not installed with the agent.")
    try:
        url = security.check_url(req.backend_url)
        adapter = get_adapter()
        why = adapter.unavailable_reason()
    except RemoteError as exc:
        return _refuse(exc.code, exc.message)
    if why:
        return _refuse("unavailable", why)
    if busy():
        if _link.session.session_id == req.session_id:
            return {"ok": True, "session_id": req.session_id, "state": _link.session.state}
        return _refuse("busy", "A remote desktop session is already open on this PC.")
    from agent.services import remote_view
    if remote_view._state.active:
        return _refuse("busy", "The browser remote view is open. End it first.")
    _link = RemoteLink(url, req.session_id, req.token, req.requester, req.code, req.expires_in, adapter, req.phone_id)
    return {"ok": True, "session_id": req.session_id, "state": "connecting"}


# ---- trusted phones (this PC's own list: the desktop app can show it and remove from it, never add to it)

@router.get("/trusted")
async def trusted_list():
    return {"phones": trusted_phones.listing()}


@router.delete("/trusted/{entry_id}")
async def trusted_remove(entry_id: str):
    return {"ok": trusted_phones.remove(entry_id[:16])}


@router.post("/trusted/clear")
async def trusted_clear():
    trusted_phones.clear()
    return {"ok": True}


@router.post("/stop")
async def stop(req: StopRequest):
    if not _link or not busy():
        return {"ok": True, "state": "idle"}
    if req.session_id and req.session_id != _link.session.session_id:
        return _refuse("unknown_session", "That session is not the one open.")
    await _link.stop(req.reason if req.reason in session_manager.MESSAGES else "stopped_on_pc")
    return {"ok": True, "state": "ended"}


@router.get("/status")
async def status():
    if _link:
        return {"active": busy(), **_link.session.status()}
    return {"active": False, "state": "idle", "control": control.snapshot()}


@router.post("/ai/begin")
async def ai_begin(req: TaskBegin):
    return control.begin(req.task_id, req.label)


@router.post("/ai/end")
async def ai_end(req: TaskEnd):
    control.end(req.task_id, req.error)
    return {"ok": True}


@router.get("/ai/state")
async def ai_state():
    return {**control.snapshot(), "generation": control.generation}


@router.post("/ai/resume")
async def ai_resume():
    if busy():
        return _refuse("busy", "A phone is in control. Resume from the phone, or end remote access first.")
    control.resume()
    return {"ok": True}


async def shutdown() -> None:
    if _link and _link.running:
        await _link.stop("agent_shutdown")
