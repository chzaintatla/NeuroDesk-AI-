"""Who drives the PC: the user, the AI, or both with the user first.

manual         the user drives. AI tasks wait where they are.
ai             the AI drives. The user's mouse and keys are refused until they pause it or take control.
collaborative  the AI works; the moment the user touches the screen while it works it is paused until they resume it.

AI work meets the lock three times:
  * the desktop app asks before it starts a task (begin / end, via /remote/ai/*);
  * the agent's endpoints that change something wait before they run (ControlGateMiddleware);
  * each AI mouse or keyboard action takes `ai_input()`, so a pause lands between two actions, not inside a typed word, and
    never at the same moment as the user's own input.
A paused task is not cancelled: it waits and then goes on. Stop cancels what is waiting or running and, unlike Emergency
Stop, does not refuse later work or end the remote session. With no remote session and no pause, none of this has any effect."""
import asyncio
import contextlib
import contextvars
import json
import threading
import time
from typing import Callable, Dict, List, Optional

from agent.services import stop_control

MODES = ("manual", "ai", "collaborative")
RECENT_TASK_SECONDS = 20.0  # between two steps of a screen-reading task no task is running: touching then must still pause it
HUMAN_SETTLE_SECONDS = 1.5
TASK_FORGET_SECONDS = 2 * 60 * 60

_task_generation: contextvars.ContextVar = contextvars.ContextVar("ai_task_generation", default=None)


class Stopped(Exception):
    code = "stopped"
    message = "Stopped by the user."

    def __init__(self):
        super().__init__(self.message)


class ControlLock:
    def __init__(self):
        self._lock = threading.RLock()
        self.input = threading.RLock()  # held for each single action, the user's or the AI's
        self.reset()

    def reset(self) -> None:
        with self._lock:
            self.mode = "collaborative"
            self.reason: Optional[str] = None  # user | manual | takeover
            self.approval_pending = False
            self.session = False
            self.generation = 0
            self.tasks: Dict[str, dict] = {}
            self.last_error: Optional[str] = None
            self._last_task = self._last_human = float("-inf")
            self._listeners: List[Callable[[], None]] = []

    # ---------------------------------------------------------------- state

    def listen(self, fn: Callable[[], None]) -> Callable[[], None]:
        with self._lock:
            self._listeners.append(fn)

        def off():
            with self._lock:
                if fn in self._listeners:
                    self._listeners.remove(fn)
        return off

    def _changed(self) -> None:
        for fn in list(self._listeners):
            try:
                fn()
            except Exception:
                pass

    @property
    def paused(self) -> bool:
        return bool(self.reason or self.approval_pending)

    def ai_must_wait(self) -> bool:
        return self.paused or (self.session and time.monotonic() - self._last_human < HUMAN_SETTLE_SECONDS)

    def snapshot(self) -> dict:
        with self._lock:
            now = time.monotonic()
            for key in [k for k, t in self.tasks.items() if now - t["at"] > TASK_FORGET_SECONDS]:
                del self.tasks[key]  # the desktop app died before it could say the task ended
            tasks = [{k: v for k, v in t.items() if k not in ("at", "generation")} for t in self.tasks.values()]
            return {"mode": self.mode, "paused": self.paused, "pause_reason": "approval" if self.approval_pending else self.reason,
                    "tasks": tasks, "working": any(t["status"] == "running" for t in tasks), "error": self.last_error}

    # ---------------------------------------------------------------- the user

    def set_approval_pending(self, pending: bool) -> None:
        # nothing automatic may be clicking or typing while the person at the PC is being asked
        with self._lock:
            self.approval_pending = pending
        self._changed()

    def session_started(self) -> None:
        with self._lock:
            self.session, self.mode, self.approval_pending = True, "collaborative", False
            self._last_human = float("-inf")
            if self.reason in ("manual", "takeover"):
                self.reason = None
        self._changed()

    def session_ended(self) -> None:
        with self._lock:
            self.session = self.approval_pending = False
            self.mode = "collaborative"
            # work the user paused stays paused (the desktop banner offers Resume); it must not start typing as they walk away
            self.reason = "user" if self.reason and self.tasks else None
        self._changed()

    def set_mode(self, mode: str) -> None:
        if mode not in MODES:
            raise ValueError(mode)
        with self._lock:
            self.mode = mode
            self.reason = "manual" if mode == "manual" else None
            if mode == "ai":
                self._last_human = float("-inf")
        self._changed()

    def pause(self) -> None:
        with self._lock:
            self.reason = "user"
        self._changed()

    def resume(self) -> None:
        with self._lock:
            self.reason = None
            self._last_human = float("-inf")
            if self.mode == "manual":
                self.mode = "collaborative"
        self._changed()

    def before_human_input(self) -> bool:
        """False: the AI has control and this input is refused. Otherwise the AI is paused first where needed."""
        changed = False
        with self._lock:
            if self.mode == "ai" and not self.reason:
                return False
            self._last_human = now = time.monotonic()
            if self.mode == "collaborative" and not self.reason and (self.tasks or now - self._last_task < RECENT_TASK_SECONDS):
                self.reason, changed = "takeover", True
        if changed:
            self._changed()
        return True

    def stop(self) -> None:
        with self._lock:
            self.generation += 1
            self.tasks.clear()
            self._last_task = float("-inf")
            self.last_error = None
            self.reason = "manual" if self.session and self.mode == "manual" else None
        self._changed()

    # ---------------------------------------------------------------- tasks

    def begin(self, task_id: str, label: str) -> dict:
        """Asked by the desktop app until it says "run"."""
        with self._lock:
            task = self.tasks.get(task_id)
            if task is None:
                task = self.tasks[task_id] = {"id": task_id, "label": label, "action": "", "step": 0, "total": 0,
                                              "status": "waiting", "generation": self.generation, "at": time.monotonic()}
                self.last_error = None
            before = task["status"]
            if stop_control.is_stopped():
                del self.tasks[task_id]
                state = "stopped"
            elif self.ai_must_wait():
                task["status"] = state = "waiting"
            else:
                task["status"], state = "running", "run"
            out = {"state": state, "generation": self.generation}
            changed = state == "stopped" or task["status"] != before or state == "run"
        if changed:
            self._changed()
        return out

    def end(self, task_id: str, error: Optional[str] = None) -> None:
        with self._lock:
            if self.tasks.pop(task_id, None) is not None:
                self._last_task = time.monotonic()
                if error:
                    self.last_error = error[:300]
        self._changed()

    def note(self, action: str, step: int = 0, total: int = 0) -> None:
        """What the AI is doing right now, shown on the phone."""
        with self._lock:
            if not self.tasks:
                return
            list(self.tasks.values())[-1].update(action=action[:160], step=step, total=total)
        self._changed()

    # ---------------------------------------------------------------- waiting (AI side)

    def checkpoint(self) -> bool:
        """Waits while paused. True if it had to wait. Raises Stopped."""
        generation = _task_generation.get()
        if generation is None:
            generation = self.generation
        waited = False
        while True:
            if stop_control.is_stopped() or generation != self.generation:
                raise Stopped()
            if not self.ai_must_wait():
                return waited
            waited = True
            time.sleep(0.15)

    @contextlib.contextmanager
    def ai_input(self, label: str = "", front: Optional[Callable[[], bool]] = None):
        """One AI input action. `front` says whether its window is still where the keys would land; asked after waiting."""
        if label:
            self.note(label)
        waited = False
        while True:
            waited = self.checkpoint() or waited
            self.input.acquire()
            if not self.ai_must_wait():
                break
            self.input.release()
        try:
            if waited and front and not front():
                raise FocusLost()
            yield
        finally:
            self.input.release()


class FocusLost(Exception):
    code = "focus_changed"
    message = "You changed windows while the AI was paused, so it did not type there. Ask it again."

    def __init__(self):
        super().__init__(self.message)


control = ControlLock()

# operations that only read: they keep working while the user has control
READ_ONLY = {
    "/apps/op": {"installed", "running", "window_list", "recent_projects", "system_profile", "outlook_mail"},
    "/files/op": {"list_drives", "list_directory", "details", "search", "search_folders", "verify_zip"},
    "/terminal/op": {"discover", "list", "output", "cancel", "close", "sw_find", "sw_details", "sw_check", "svc_status", "sw_version", "sw_upgradable"},
    "/browser/op": {"discover", "state", "list_tabs", "list_windows", "get_window_state"},
}
GATED = set(READ_ONLY) | {"/execute", "/plan/execute", "/app/open", "/app/close", "/app/install", "/app/kill", "/browser/open", "/browser/search",
                          "/system/run", "/system/shutdown", "/system/restart", "/window/action", "/window/snap", "/ide/open", "/ide/file",
                          "/mail/request", "/dev/run", "/screen/click"}


class ControlGateMiddleware:
    """Holds the agent's changing requests while the user has control. A pure ASGI app, so the task's generation reaches the thread pool."""

    def __init__(self, app, lock: ControlLock = control):
        self.app, self.control = app, lock

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or scope["method"] != "POST" or scope["path"] not in GATED:
            return await self.app(scope, receive, send)
        parts, more = [], True
        while more:
            msg = await receive()
            if msg["type"] == "http.disconnect":
                return
            parts.append(msg.get("body", b""))
            more = msg.get("more_body", False)
        body, sent = b"".join(parts), False

        async def replay():
            nonlocal sent
            if sent:
                return await receive()
            sent = True
            return {"type": "http.request", "body": body, "more_body": False}

        reads = READ_ONLY.get(scope["path"])
        if reads:
            try:
                if json.loads(body or b"{}").get("op") in reads:
                    return await self.app(scope, replay, send)
            except (ValueError, AttributeError, TypeError):
                pass  # the endpoint refuses it properly
        generation = self.control.generation
        while self.control.ai_must_wait() and not stop_control.is_stopped() and generation == self.control.generation:
            await asyncio.sleep(0.15)
        if generation != self.control.generation:
            from starlette.responses import JSONResponse
            answer = {"ok": False, "status": "cancelled", "code": "stopped", "error": Stopped.message, "output": Stopped.message}
            return await JSONResponse(answer)(scope, replay, send)
        token = _task_generation.set(generation)
        try:
            await self.app(scope, replay, send)
        finally:
            _task_generation.reset(token)
