"""One remote desktop session on this PC, from the question to the end.

connecting -> awaiting_approval -> active -> ended. One at a time, never next to the browser-only remote view. Nothing is
captured or injected outside "active". It ends on Stop from either side, the banner, Emergency Stop, a lock, revocation, no
input for 30 minutes without an AI task, the phone or server away for 2 minutes, or after 4 hours."""
import asyncio
import base64
import concurrent.futures
import io
import json
import logging
import secrets
import time
from dataclasses import dataclass
from typing import Callable, Dict, Optional

from agent.remote import permission_manager, security, trusted_phones, video_streamer
from agent.remote.application_manager import ApplicationManager
from agent.remote.browser_controller import BrowserController
from agent.remote.control_lock import ControlLock, control
from agent.remote.input_controller import INPUT_EVENTS, InputController
from agent.remote.permission_manager import PermissionManager
from agent.remote.platform_adapter import PlatformAdapter, RemoteError
from agent.remote.window_manager import WindowManager
from agent.services import stop_control

log = logging.getLogger("neurodesk.remote.session")

MAX_SECONDS = 4 * 60 * 60
IDLE_SECONDS = 30 * 60
PHONE_AWAY_SECONDS = 120
RELEASE_HELD_SECONDS = 5  # the phone pings every 2 seconds; silence means nobody is holding that key
CONFIRM_SECONDS = 45
MAX_QUEUE = 500
MAX_MESSAGES_PER_SECOND = 300

MESSAGES = {
    "denied": "Remote access was not approved on the PC.",
    "stopped_on_pc": "Remote access was ended on the PC.",
    "indicator_lost": "The remote-access banner was closed on the PC, so access ended.",
    "emergency_stop": "Emergency Stop is on.",
    "locked": "The PC was locked, so remote access ended.",
    "idle": "Ended after 30 minutes without use.",
    "expired": "The session reached its 4 hour limit. Connect again.",
    "phone_away": "The phone was away for too long.",
    "server_lost": "The PC lost the connection to the server.",
    "phone_disconnected": "Disconnected.",
    "revoked": "This PC's pairing was revoked.",
    "agent_shutdown": "The NeuroDesk agent on the PC closed.",
    "error": "Remote access ended because of a problem on the PC.",
}

# these change the desktop, so the control lock applies to them as it does to mouse and keys
DESKTOP_CHANGES = {"window_switch", "window_action", "app_open", "app_close", "browser_action"}
AUDITED = DESKTOP_CHANGES | {"monitor_select", "screenshot_request"}


@dataclass
class Confirmation:
    kind: str
    data: dict
    window_id: int
    why: str
    expires: float


class RemoteSession:
    def __init__(self, session_id: str, requester: str, code: str, adapter: PlatformAdapter, send: Callable[[dict], None],
                 lock: ControlLock = control, expires_in: float = MAX_SECONDS, phone_id: str = ""):
        self.session_id, self.requester, self.code = session_id, requester, code
        self.phone_id = phone_id if trusted_phones.valid(phone_id) else ""
        self.adapter, self._send, self.lock = adapter, send, lock
        self.state = "connecting"
        self.ended_reason: Optional[str] = None
        self.ended = asyncio.Event()
        self._loop = asyncio.get_running_loop()
        self._input_thread = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="remote-input")
        self._slow = concurrent.futures.ThreadPoolExecutor(max_workers=3, thread_name_prefix="remote-ops")
        self.permissions = PermissionManager(adapter, session_id)
        self._monitors = []
        self._monitor_index = 0
        self.input = InputController(adapter, lambda: self.monitor)
        self.windows = WindowManager(adapter)
        self.apps = ApplicationManager(adapter)
        self.browser = BrowserController(adapter)
        self.video = video_streamer.VideoStreamer(adapter, lambda: (self.monitor, len(self._monitors)), self._live, self.receive_text)
        self._typed = security.TypedLine()
        self._confirmations: Dict[str, Confirmation] = {}
        self._events: list = []
        self._event_ready = asyncio.Event()
        self._jobs: set = set()
        self._unlisten = None
        now = time.monotonic()
        self._expires = now + max(60.0, min(float(expires_in), MAX_SECONDS))
        self._last_input = self._last_phone = now
        self._rate = (now, 0)
        self._cursor_sent = 0.0
        self._active_window: dict = {}
        self._secure = False

    @property
    def monitor(self):
        return self._monitors[min(self._monitor_index, len(self._monitors) - 1)]

    def _live(self) -> bool:
        return self.state == "active" and not stop_control.is_stopped()

    def _spawn(self, coro) -> None:
        task = self._loop.create_task(coro)
        self._jobs.add(task)
        task.add_done_callback(self._jobs.discard)

    def _from_thread(self, fn, *args) -> None:
        if not self._loop.is_closed():
            self._loop.call_soon_threadsafe(fn, *args)

    async def _run(self, pool, fn, *args):
        return await self._loop.run_in_executor(pool, fn, *args)

    def emit(self, kind: str, data: Optional[dict] = None, rid: Optional[str] = None, fast: bool = False) -> None:
        msg = {"type": kind, "data": data or {}}
        if rid:
            msg["id"] = rid
        if fast and self.video.send(json.dumps(msg)):
            return
        self._send(msg)

    def audit(self, action: str, detail: str = "") -> None:
        permission_manager.audit(self.session_id, action, detail)
        self.emit("audit", {"action": action, "detail": permission_manager.one_line(detail, 200)})

    # ---------------------------------------------------------------- start and end

    async def start(self) -> None:
        """Asks the person at the PC. Returns when the session is active or has ended."""
        why = self.adapter.unavailable_reason()
        if why or stop_control.is_stopped():
            return await self.end("unavailable" if why else "emergency_stop", why)
        self.state = "awaiting_approval"
        self.lock.set_approval_pending(True)
        self.emit_status()
        self.audit("remote_approval_asked", f"asked by {self.requester}")
        try:
            # a thread of its own: the question can be open for a minute (it is skipped for a phone this PC trusts)
            approved = await self._run(None, self.permissions.request_approval, self.requester, self.code, self.phone_id)
        except Exception:
            log.exception("the approval question failed")
            approved = False
        if self.state != "awaiting_approval":
            return  # ended while the question was open: a late Yes counts for nothing
        if not approved or stop_control.is_stopped():
            return await self.end("denied" if not approved else "emergency_stop")
        try:
            why = self.adapter.unavailable_reason()
            if why:
                return await self.end("unavailable", why)
            self._monitors = await self._run(self._slow, self.adapter.monitors)
            if not self._monitors:
                return await self.end("unavailable", "The PC has no screen to share.")
            await self._run(self._slow, self.permissions.show_banner, self.requester,
                            lambda: self._from_thread(self.request_end, "stopped_on_pc"),
                            lambda: self._from_thread(self.request_end, "indicator_lost"))
        except RemoteError as exc:
            return await self.end("unavailable", exc.message)
        except Exception:
            log.exception("the session could not start")
            return await self.end("error")
        if self.state != "awaiting_approval":
            await asyncio.to_thread(self.permissions.hide_banner)
            return
        self.state = "active"
        self._last_input = self._last_phone = time.monotonic()
        self.lock.session_started()
        self._unlisten = self.lock.listen(lambda: self._from_thread(self.emit_status))
        trusted = self.permissions.trusted_phone
        self.audit("remote_approved", "trusted phone, no question" if trusted else "approved on the PC")
        self._spawn(self._consume())
        self._spawn(self._watch())
        self.emit_status()
        if self.phone_id and not trusted:
            self._spawn(self._offer_trust())

    async def _offer_trust(self) -> None:
        """Asked after the session started, so that Yes does not wait for the second question."""
        try:
            if await asyncio.to_thread(self.permissions.offer_trust, self.requester, self.phone_id):
                self.audit("phone_trusted", "this phone connects without asking from now on")
        except Exception:
            log.exception("the trusted-phone question failed")

    def request_end(self, reason: str) -> None:
        if self.state != "ended":
            self._loop.create_task(self.end(reason))

    async def end(self, reason: str, message: Optional[str] = None) -> None:
        if self.state == "ended":
            return
        was, self.state = self.state, "ended"
        self.ended_reason = reason
        text = message or MESSAGES.get(reason, "Remote access ended.")
        if self._unlisten:
            self._unlisten()
        me = asyncio.current_task()
        for job in list(self._jobs):
            if job is not me:
                job.cancel()
        try:
            if was == "awaiting_approval":
                await asyncio.to_thread(self.permissions.cancel_question)
            await self._run(self._input_thread, self.input.release_all)
            await self.video.close()
            await asyncio.to_thread(self.permissions.hide_banner)
        except Exception:
            log.exception("cleaning up the session failed")
        finally:
            if was in ("awaiting_approval", "active"):
                self.lock.session_ended()
            self._input_thread.shutdown(wait=False)
            self._slow.shutdown(wait=False)
            self._confirmations.clear()
            self.audit("remote_denied" if reason == "denied" else "remote_ended", reason)
            self.emit("session_end", {"reason": reason, "message": text})
            self.ended.set()

    def status(self) -> dict:
        out = {"state": self.state, "session_id": self.session_id, "requester": self.requester, "platform": self.adapter.name,
               "limitations": self.adapter.limitations, "control": self.lock.snapshot(), "ended_reason": self.ended_reason}
        if self.state == "active" and self._monitors:
            out.update(monitors=[m.as_dict() for m in self._monitors], monitor=self.monitor.index,
                       resolution={"width": self.monitor.width, "height": self.monitor.height},
                       active_window=self._active_window, secure_screen=self._secure, video=self.video.stats(),
                       expires_in=max(0, int(self._expires - time.monotonic())))
        return out

    def emit_status(self) -> None:
        if self.state != "ended":
            self.emit("connection_status", self.status())

    # ---------------------------------------------------------------- incoming

    def receive_text(self, text: str) -> None:
        if len(text) > security.MAX_MESSAGE:
            return
        try:
            message = json.loads(text)
        except ValueError:
            return
        self.receive(message)

    def receive(self, message) -> None:
        """An event from the phone, by data channel or through the server."""
        if self.state == "ended":
            return
        now = time.monotonic()
        since, count = self._rate
        self._rate = (now, 1) if now - since >= 1 else (since, count + 1)
        try:
            kind, data, rid = security.parse(message)
        except RemoteError as exc:
            return self._reply("", None, error=exc)
        self._last_phone = now
        if kind == "ping":
            return self.emit("pong", data, fast=True)
        if self.state != "active":
            return self._reply(kind, rid, error=RemoteError("not_active", "The PC has not approved remote access."))
        if kind in ("agent_pause", "agent_resume", "agent_stop", "control_mode_change"):
            return self._control(kind, data, rid)  # never queued: pausing and stopping must work while input is busy
        if kind == "connection_status":
            if data.get("foreground") is False:
                self._release()
            return self.emit_status()
        if self._rate[1] > MAX_MESSAGES_PER_SECOND and kind not in ("mouse_up", "key_up"):
            return
        if kind == "mouse_move" and self._events and self._events[-1][0] == "mouse_move":
            last = self._events[-1][1]  # only where the pointer ends up matters
            if "x" in data:
                self._events[-1] = (kind, data, rid)
                return
            if "x" not in last:
                for axis in ("dx", "dy"):
                    last[axis] = max(-1.0, min(1.0, last.get(axis, 0.0) + data.get(axis, 0.0)))
                return
        if len(self._events) >= MAX_QUEUE and kind not in ("mouse_up", "key_up"):
            return self._reply(kind, rid, error=RemoteError("busy", "The PC is still working through earlier input."))
        self._events.append((kind, data, rid))
        self._event_ready.set()

    def _release(self) -> None:
        self._spawn(self._run(self._input_thread, self.input.release_all))

    def _control(self, kind: str, data: dict, rid: Optional[str]) -> None:
        self._last_input = time.monotonic()
        if kind in ("agent_resume", "agent_stop") or data.get("mode") == "ai":
            self._release()  # the AI must not type with the user's Ctrl still down
        if kind == "agent_pause":
            self.lock.pause()
        elif kind == "agent_resume":
            self.lock.resume()
        elif kind == "agent_stop":
            self.lock.stop()
            self._spawn(asyncio.to_thread(stop_running_work))
        else:
            self.lock.set_mode(data["mode"])
        self.audit(kind, data.get("mode", ""))
        self._reply(kind, rid)
        self.emit_status()

    # ---------------------------------------------------------------- carrying out

    async def _consume(self) -> None:
        while self.state == "active":
            await self._event_ready.wait()
            self._event_ready.clear()
            while self._events and self.state == "active":
                kind, data, rid = self._events.pop(0)
                try:
                    await self._handle(kind, data, rid)
                except RemoteError as exc:
                    self._reply(kind, rid, error=exc)
                except Exception:
                    log.exception("%s failed", kind)
                    self._reply(kind, rid, error=RemoteError("failed", "That did not work on the PC."))

    def _take_control(self) -> None:
        if not self.lock.before_human_input():
            raise RemoteError("ai_has_control", "The AI has control. Pause it or switch to Manual to take over.")
        self._last_input = time.monotonic()

    async def _handle(self, kind: str, data: dict, rid: Optional[str]) -> None:
        if kind in INPUT_EVENTS:
            if kind in ("key_up", "mouse_up"):  # letting go is always allowed
                await self._run(self._input_thread, self.input.apply, kind, data)
            else:
                self._take_control()
                await self._run(self._input_thread, self._inject, kind, data, None)
            if self.video.track:
                self.video.track.wake()
            if rid:
                self._reply(kind, rid)
            if kind.startswith("mouse"):
                self._send_cursor()
        elif kind == "confirm_action":
            await self._confirm(data, rid)
        elif kind in DESKTOP_CHANGES:
            self._take_control()
            self._spawn(self._operation(kind, data, rid))  # opening an app takes seconds and must not hold up the pointer
        elif kind in ("window_list", "app_list", "screenshot_request"):
            if not data.get("frame"):  # the low-bandwidth view asks by itself: that is not someone using the PC (the idle limit still counts)
                self._last_input = time.monotonic()
            self._spawn(self._operation(kind, data, rid))
        elif kind == "quality_change":
            self.video.ladder.set_mode(data["quality"])
            self._reply(kind, rid)
            self.emit_status()
        elif kind == "monitor_select":
            monitors = await self._run(self._slow, self.adapter.monitors)
            if data["index"] >= len(monitors):
                raise RemoteError("bad_args", "That monitor is not connected.")
            await self._run(self._input_thread, self.input.release_all)
            self._monitors, self._monitor_index = monitors, data["index"]
            self._confirmations.clear()
            self.audit(kind, str(data["index"]))
            self._reply(kind, rid)
            self.emit_status()

    def _inject(self, kind: str, data: dict, confirmed_window: Optional[int]) -> None:
        with self.lock.input:  # never at the same moment as an AI action
            if not self._live():
                return
            if kind not in ("mouse_move", "mouse_scroll"):
                window = self.input.target_window(kind, data)
                if confirmed_window is not None:
                    if window.id != confirmed_window:
                        raise RemoteError("target_changed", "The window changed, so the confirmed action was not sent.")
                else:
                    why = security.risk(kind, data, window, self._typed.text, self.input.keyboard.held)
                    if why:
                        waiting = dict(data)
                        if kind.startswith("mouse") and "x" not in waiting:
                            # the pointer may move while the question is open
                            waiting["x"], waiting["y"] = self.monitor.relative(*self.input.mouse.target())
                        self._from_thread(self._ask, kind, waiting, window.id, why, window.title)
                        return
            self.input.apply(kind, data)
            self._typed.note(kind, data)

    def _ask(self, kind: str, data: dict, window_id: int, why: str, title: str) -> None:
        now = time.monotonic()
        self._confirmations = {k: c for k, c in self._confirmations.items() if c.expires > now}
        if any((c.kind, c.data, c.window_id) == (kind, data, window_id) for c in self._confirmations.values()):
            return
        cid = secrets.token_urlsafe(9)
        self._confirmations[cid] = Confirmation(kind, data, window_id, why, now + CONFIRM_SECONDS)
        self.emit("confirmation_required", {"confirmation_id": cid, "action": kind, "reason": why, "window": title[:120], "expires_in": CONFIRM_SECONDS})

    async def _confirm(self, data: dict, rid: Optional[str]) -> None:
        c = self._confirmations.pop(data["confirmation_id"], None)
        if c is None or c.expires < time.monotonic():
            raise RemoteError("confirmation_expired", "That confirmation expired. Do the action again.")
        self.audit("confirm_approved" if data["approve"] else "confirm_refused", c.why)
        if data["approve"]:
            self._take_control()
            await self._run(self._input_thread, self._inject, c.kind, c.data, c.window_id)
        self._reply("confirm_action", rid)

    async def _operation(self, kind: str, data: dict, rid: Optional[str]) -> None:
        call = {
            "window_list": self.windows.list,
            "window_switch": lambda: self.windows.switch(data["window_id"]),
            "window_action": lambda: self.windows.act(data),
            "app_list": self.apps.list,
            "app_open": lambda: self.apps.open(data.get("app_id"), data.get("name")),
            "app_close": lambda: self.apps.close(data.get("window_id"), data.get("name")),
            "browser_action": lambda: self.browser.run(data["action"], data.get("value", "")),
            "screenshot_request": lambda: self._screenshot(data),
        }[kind]
        try:
            result = await self._run(self._slow, call)
            self._reply(kind, rid, result or {})
            if kind in AUDITED and not (kind == "screenshot_request" and data.get("frame")):
                # what was done; not the address or the search words
                self.audit(kind, str(data.get("action") or data.get("name") or (result or {}).get("name") or ""))
        except RemoteError as exc:
            self._reply(kind, rid, error=exc)
        except Exception:
            log.exception("%s failed", kind)
            self._reply(kind, rid, error=RemoteError("failed", "That did not work on the PC."))

    def _screenshot(self, want: Optional[dict] = None) -> dict:
        """One picture of the screen. width / quality ask for a smaller, lighter one (the phone's low-bandwidth view)."""
        from PIL import Image
        want = want or {}
        data, w, h = self.adapter.grab(self.monitor)
        img = Image.frombuffer("RGBA", (w, h), data, "raw", "BGRA", 0, 1).convert("RGB")
        side = int(want.get("width") or 2560)
        img.thumbnail((side, side))
        for quality in ((int(want["quality"]),) if want.get("quality") else (88, 70, 50)):
            out = io.BytesIO()
            img.save(out, "JPEG", quality=quality)
            if out.tell() <= 1_300_000:
                return {"image_base64": base64.b64encode(out.getvalue()).decode("ascii"), "width": img.width, "height": img.height}
        raise RemoteError("too_large", "The screenshot is too large to send.")

    def _reply(self, kind: str, rid: Optional[str], result: Optional[dict] = None, error: Optional[RemoteError] = None) -> None:
        body = {"event": kind, "ok": error is None}
        if error is not None:
            body.update(code=error.code, error=error.message)
        elif result is not None:
            body["result"] = result
        self.emit("result", body, rid)

    def _send_cursor(self) -> None:
        now = time.monotonic()
        if now - self._cursor_sent > 0.1:
            self._cursor_sent = now
            x, y = self.monitor.relative(*self.adapter.cursor())
            self.emit("cursor", {"x": round(x, 4), "y": round(y, 4)}, fast=True)

    # ---------------------------------------------------------------- watching over it

    async def _watch(self) -> None:
        tick = 0
        while self.state == "active":
            await asyncio.sleep(1)
            try:
                reason = await self._check()
                if reason:
                    await self.end(reason)
                    return
                tick += 1
                if tick % 3 == 0:
                    await self.video.sample_network()
                self.emit_status()
            except Exception:
                log.exception("session check failed")

    async def _check(self) -> Optional[str]:
        now = time.monotonic()
        if stop_control.is_stopped():
            return "emergency_stop"
        if now > self._expires:
            return "expired"
        silent = now - self._last_phone
        if silent > PHONE_AWAY_SECONDS:
            return "phone_away"
        if now - self._last_input > IDLE_SECONDS and not self.lock.snapshot()["working"]:
            return "idle"
        if silent > RELEASE_HELD_SECONDS and (self.input.mouse.held or self.input.keyboard.held):
            await self._run(self._input_thread, self.input.release_all)
        locked, secure, window, monitors = await self._run(self._slow, lambda: (
            self.adapter.unavailable_reason(), self.adapter.secure_screen(), self.adapter.active_window(), self.adapter.monitors()))
        if locked:
            return "locked"
        self._secure = secure
        self._active_window = {"title": window.title, "process": window.process}
        if monitors and monitors != self._monitors:  # a screen was plugged in or out, or the resolution changed
            self._monitors, self._monitor_index = monitors, min(self._monitor_index, len(monitors) - 1)
        return None


def stop_running_work() -> None:
    """Stop for the AI: ends what it is running, without Emergency Stop's refusal of later work."""
    stop_control.terminate_running()
    try:
        from agent.services import terminal
        terminal.cancel_all()
    except Exception:
        log.exception("stopping terminal commands failed")
