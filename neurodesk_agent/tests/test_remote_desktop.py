"""Remote desktop: event validation, confirmations, the control lock, session approval and input, on a fake OS (no real input)."""
import asyncio
import threading
import time

import pytest

from agent.remote import security
from agent.remote.control_lock import ControlLock, Stopped
from agent.remote.platform_adapter import Monitor, PlatformAdapter, RemoteError, WindowInfo
from agent.remote.session_manager import RemoteSession
from agent.remote.video_streamer import QualityLadder
from agent.services import stop_control


class FakeOS(PlatformAdapter):
    name = "fake"

    def __init__(self, answer=True):
        self.log, self.answer = [], answer
        self.window = WindowInfo(1, "Notes", "notepad.exe")
        self.banner = False

    def unavailable_reason(self): return None
    def monitors(self): return [Monitor(0, 0, 0, 1000, 500, True), Monitor(1, 1000, 0, 800, 600)]
    def grab(self, m): return bytes(4 * m.width * m.height), m.width, m.height
    def cursor(self): return (10, 10)
    def move(self, x, y): self.log.append(("move", x, y))
    def button(self, b, down): self.log.append(("button", b, down))
    def wheel(self, v, h): self.log.append(("wheel", v, h))
    def key(self, k, down): self.log.append(("key", k, down))
    def combo(self, keys): self.log.append(("combo", tuple(keys)))
    def type_text(self, t): self.log.append(("type", t))
    def active_window(self): return self.window
    def windows(self): return [self.window]
    def window_action(self, i, a, **k): self.log.append(("window", i, a)); return {"verified": True}
    def applications(self): return [{"id": "app1", "name": "Notepad"}]
    def launch(self, i): self.log.append(("launch", i)); return {"name": "Notepad", "verified": True}
    def open_url(self, u): self.log.append(("url", u))
    def ask(self, title, text, timeout): self.log.append(("ask", text)); return self.answer

    def show_indicator(self, text, on_stop, on_lost):
        self.banner = True
        return lambda: setattr(self, "banner", False)


@pytest.fixture(autouse=True)
def clean():
    stop_control.resume()
    yield
    stop_control.resume()


# ---------------------------------------------------------------- validation

def test_unknown_events_and_fields_are_refused():
    for bad in ({"type": "rm_rf"}, {"type": "mouse_click", "data": {"x": 2, "y": 0}}, {"type": "mouse_click", "data": {"x": 0.5}},
                {"type": "keyboard_type", "data": {"text": "a", "extra": 1}}, {"type": "keyboard_shortcut", "data": {"keys": []}},
                {"type": "mouse_scroll", "data": {"dy": 99999}}, {"type": "browser_action", "data": {"action": "navigate", "value": "x" * 5000}},
                {"type": "mouse_click", "data": {"x": float("nan"), "y": 0}}, "string", None):
        with pytest.raises(RemoteError):
            security.parse(bad)
    kind, data, rid = security.parse({"type": "keyboard_shortcut", "data": {"keys": ["Control", "C"]}, "id": "r1"})
    assert (kind, data["keys"], rid) == ("keyboard_shortcut", ["ctrl", "c"], "r1")


def test_only_https_servers():
    assert security.check_url("https://x.example.com/") == "https://x.example.com"
    assert security.check_url("http://127.0.0.1:8001") == "http://127.0.0.1:8001"
    for bad in ("http://evil.example.com", "ftp://x", "https://u:p@x.com", ""):
        with pytest.raises(RemoteError):
            security.check_url(bad)


def test_risky_actions_need_confirmation():
    term = WindowInfo(2, "PowerShell", "powershell.exe")
    notes = WindowInfo(1, "Notes", "notepad.exe")
    assert security.risk("keyboard_press", {"key": "enter"}, term)
    assert security.risk("keyboard_type", {"text": "ls\n"}, term)
    assert security.risk("keyboard_type", {"text": "x"}, term) is None
    assert security.risk("keyboard_press", {"key": "enter"}, notes, typed="rm -rf /")
    assert security.risk("keyboard_press", {"key": "enter"}, notes) is None
    assert security.risk("mouse_click", {}, WindowInfo(3, "Checkout - Payment", "chrome.exe"))
    assert security.risk("mouse_click", {}, notes) is None


# ---------------------------------------------------------------- control lock

def test_user_input_pauses_the_ai_and_resume_continues():
    lock = ControlLock()
    lock.session_started()
    assert lock.begin("1", "task")["state"] == "run"
    assert lock.before_human_input() and lock.paused and lock.snapshot()["pause_reason"] == "takeover"
    assert lock.begin("2", "other")["state"] == "waiting"
    lock.resume()
    assert not lock.paused and lock.begin("2", "other")["state"] == "run"


def test_ai_mode_refuses_the_user_and_manual_pauses_the_ai():
    lock = ControlLock()
    lock.session_started()
    lock.set_mode("ai")
    assert lock.before_human_input() is False
    lock.pause()
    assert lock.before_human_input() is True
    lock.set_mode("manual")
    assert lock.paused and lock.begin("1", "t")["state"] == "waiting"


def test_stop_cancels_waiting_work_and_a_pause_blocks_ai_input():
    lock = ControlLock()
    lock.session_started()
    lock.pause()
    result = []

    def worker():
        try:
            with lock.ai_input("click"):
                result.append("ran")
        except Stopped:
            result.append("stopped")

    t = threading.Thread(target=worker)
    t.start()
    time.sleep(0.4)
    assert result == []  # still waiting
    lock.stop()
    t.join(3)
    assert result == ["stopped"]


def test_emergency_stop_refuses_ai_tasks():
    lock = ControlLock()
    stop_control.request_stop()
    assert lock.begin("1", "t")["state"] == "stopped"


def test_quality_goes_down_fast_and_up_slowly():
    q = QualityLadder()
    start = q.level
    q.sample(0.2, 100)
    assert q.level == start - 1 and q.network == "poor"
    for _ in range(QualityLadder.GOOD_SAMPLES_TO_RISE):
        q.sample(0, 50)
    assert q.level == start


# ---------------------------------------------------------------- sessions

def make(answer=True):
    out = []
    os_ = FakeOS(answer)
    return RemoteSession("rd_" + "a" * 20, "me@example.com", "1234", os_, out.append, lock=ControlLock()), os_, out


def test_nothing_happens_without_the_users_yes():
    async def go():
        s, os_, out = make(answer=False)
        await s.start()
        assert s.state == "ended" and s.ended_reason == "denied" and not os_.banner
        s.receive({"type": "mouse_click", "data": {"x": 0.5, "y": 0.5}})
        assert not [e for e in os_.log if e[0] in ("button", "move", "type")]
    asyncio.run(go())


def test_approved_session_clicks_in_the_right_monitor_and_types():
    async def go():
        s, os_, out = make()
        await s.start()
        assert s.state == "active" and os_.banner
        s.receive({"type": "mouse_click", "data": {"x": 0.5, "y": 0.5}})
        s.receive({"type": "keyboard_type", "data": {"text": "héllo اردو"}})
        s.receive({"type": "keyboard_shortcut", "data": {"keys": ["ctrl", "c"]}})
        await asyncio.sleep(0.4)
        assert ("move", 500, 250) in os_.log  # round(0.5 * 999), round(0.5 * 499)
        assert ("button", "left", True) in os_.log and ("button", "left", False) in os_.log
        assert ("type", "héllo اردو") in os_.log and ("combo", ("ctrl", "c")) in os_.log
        s.receive({"type": "monitor_select", "data": {"index": 1}})
        await asyncio.sleep(0.2)
        s.receive({"type": "mouse_move", "data": {"x": 1.0, "y": 0.0}})
        await asyncio.sleep(0.2)
        assert ("move", 1799, 0) in os_.log
        await s.end("phone_disconnected")
        assert not os_.banner and out[-1]["type"] == "session_end"
    asyncio.run(go())


def test_dangerous_input_waits_for_confirmation_then_runs_only_if_window_unchanged():
    async def go():
        s, os_, out = make()
        os_.window = WindowInfo(2, "PowerShell", "powershell.exe")
        await s.start()
        s.receive({"type": "keyboard_press", "data": {"key": "enter"}})
        await asyncio.sleep(0.4)
        asked = next(m for m in out if m["type"] == "confirmation_required")
        assert ("combo", ("enter",)) not in os_.log
        s.receive({"type": "confirm_action", "data": {"confirmation_id": asked["data"]["confirmation_id"], "approve": True}})
        await asyncio.sleep(0.4)
        assert ("combo", ("enter",)) in os_.log
        s.receive({"type": "keyboard_press", "data": {"key": "enter"}})
        await asyncio.sleep(0.3)
        cid = [m for m in out if m["type"] == "confirmation_required"][-1]["data"]["confirmation_id"]
        os_.log.clear()
        os_.window = WindowInfo(9, "Other", "notepad.exe")  # the window changed while the question was open
        s.receive({"type": "confirm_action", "data": {"confirmation_id": cid, "approve": True}})
        await asyncio.sleep(0.3)
        assert ("combo", ("enter",)) not in os_.log
        await s.end("x")
    asyncio.run(go())


def test_ai_mode_refuses_user_input_and_emergency_stop_ends_session():
    async def go():
        s, os_, out = make()
        await s.start()
        s.receive({"type": "control_mode_change", "data": {"mode": "ai"}})
        s.receive({"type": "mouse_click", "data": {"x": 0.5, "y": 0.5}})
        await asyncio.sleep(0.3)
        assert not [e for e in os_.log if e[0] == "button"]
        assert any(m["type"] == "result" and m["data"].get("code") == "ai_has_control" for m in out)
        stop_control.request_stop()
        await asyncio.wait_for(s.ended.wait(), 4)
        assert s.ended_reason == "emergency_stop"
    asyncio.run(go())
