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
def clean(tmp_path, monkeypatch):
    from agent.remote import trusted_phones
    monkeypatch.setattr(trusted_phones, "store_path", lambda: tmp_path / "trusted_phones.json")  # never the real list on this PC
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


# ---------------------------------------------------------------- trusted phones

PHONE = "p" * 43
OTHER_PHONE = "q" * 43


def make_phone(phone_id, answers, requester="me@example.com"):
    """A session whose PC answers the questions in turn (True = Yes); the questions asked are logged."""
    out, os_ = [], FakeOS()
    queue = list(answers)
    os_.ask = lambda title, text, timeout: (os_.log.append(("ask", text)), queue.pop(0) if queue else False)[1]
    return RemoteSession("rd_" + "a" * 20, requester, "1234", os_, out.append, lock=ControlLock(), phone_id=phone_id), os_, out


def questions(os_):
    return [e[1] for e in os_.log if e[0] == "ask"]


def test_first_time_asks_and_then_offers_to_trust_the_phone():
    from agent.remote import trusted_phones

    async def go():
        s, os_, _ = make_phone(PHONE, [True, True])  # Yes to the code question, Yes to "trust this phone"
        await s.start()
        assert s.state == "active"
        await asyncio.sleep(0.4)
        asked = questions(os_)
        assert len(asked) == 2 and "Code:  1234" in asked[0] and "Trust this phone?" in asked[1]
        assert trusted_phones.is_trusted("me@example.com", PHONE)
        await s.end("x")
    asyncio.run(go())


def test_a_trusted_phone_starts_without_any_question_but_still_shows_the_banner():
    from agent.remote import trusted_phones
    trusted_phones.trust("me@example.com", PHONE)

    async def go():
        s, os_, _ = make_phone(PHONE, [])
        await s.start()
        assert s.state == "active" and os_.banner and questions(os_) == []
        await s.end("x")
    asyncio.run(go())


def test_no_is_remembered_as_ask_every_time():
    from agent.remote import trusted_phones

    async def go():
        s, os_, _ = make_phone(PHONE, [True, False])  # Yes, but not "trust this phone"
        await s.start()
        await asyncio.sleep(0.4)
        assert not trusted_phones.is_trusted("me@example.com", PHONE)
        await s.end("x")
        s2, os2, _ = make_phone(PHONE, [True, False])
        await s2.start()
        assert "Code:  1234" in questions(os2)[0]  # asked again
        await s2.end("x")
    asyncio.run(go())


def test_another_phone_or_account_is_not_trusted():
    from agent.remote import trusted_phones
    trusted_phones.trust("me@example.com", PHONE)

    async def go():
        for phone, who in ((OTHER_PHONE, "me@example.com"), (PHONE, "thief@example.com"), ("", "me@example.com")):
            s, os_, _ = make_phone(phone, [False], requester=who)
            await s.start()
            assert s.ended_reason == "denied" and len(questions(os_)) == 1  # it asked, and the answer was No
    asyncio.run(go())


def test_a_phone_without_a_valid_id_is_never_offered_trust():
    async def go():
        s, os_, _ = make_phone("short", [True, True])
        await s.start()
        await asyncio.sleep(0.3)
        assert len(questions(os_)) == 1  # only the code question
        await s.end("x")
    asyncio.run(go())


def test_trust_is_forgotten_after_30_unused_days_and_can_be_removed():
    from agent.remote import trusted_phones
    trusted_phones.trust("me@example.com", PHONE)
    entries = trusted_phones._load()
    entries[0]["last_used"] -= trusted_phones.TRUST_SECONDS + 5
    trusted_phones._save(entries)
    assert not trusted_phones.is_trusted("me@example.com", PHONE) and trusted_phones.listing() == []
    trusted_phones.trust("me@example.com", PHONE)
    (entry,) = trusted_phones.listing()
    assert "key" not in entry and PHONE not in str(entry)  # the list never shows the phone's secret
    assert trusted_phones.remove(entry["id"]) and not trusted_phones.is_trusted("me@example.com", PHONE)
    trusted_phones.trust("me@example.com", PHONE)
    trusted_phones.clear()
    assert trusted_phones.listing() == []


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


# ---------------------------------------------------------------- low-bandwidth view

def test_screenshot_can_ask_for_a_small_light_picture():
    import base64
    import io
    from PIL import Image

    async def go():
        s, os_, out = make()
        await s.start()
        s.receive({"type": "screenshot_request", "id": "big", "data": {}})
        s.receive({"type": "screenshot_request", "id": "small", "data": {"width": 320, "quality": 30, "frame": True}})
        await asyncio.sleep(0.8)
        got = {m["id"]: m["data"]["result"] for m in out if m["type"] == "result" and m.get("id") in ("big", "small")}
        big, small = got["big"], got["small"]
        assert small["width"] <= 320 and small["width"] < big["width"]
        assert len(base64.b64decode(small["image_base64"])) < len(base64.b64decode(big["image_base64"]))
        Image.open(io.BytesIO(base64.b64decode(small["image_base64"]))).verify()  # a real JPEG
        await s.end("x")
    asyncio.run(go())


def test_low_bandwidth_frames_are_not_logged_one_by_one_and_do_not_reset_the_idle_timer():
    async def go():
        s, os_, out = make()
        await s.start()
        before = s._last_input
        await asyncio.sleep(0.05)
        for _ in range(3):
            s.receive({"type": "screenshot_request", "data": {"width": 320, "quality": 30, "frame": True}})
        await asyncio.sleep(0.8)
        audits = [m for m in out if m["type"] == "audit" and m["data"]["action"] == "screenshot_request"]
        assert audits == [] and s._last_input == before
        s.receive({"type": "screenshot_request", "data": {}})  # a real screenshot request is a person asking: logged, and it counts
        await asyncio.sleep(0.8)
        assert [m for m in out if m["type"] == "audit" and m["data"]["action"] == "screenshot_request"] and s._last_input > before
        await s.end("x")
    asyncio.run(go())


def test_screenshot_parameters_are_checked():
    for bad in ({"width": 10}, {"width": 99999}, {"quality": 5}, {"quality": 100}, {"frame": "yes"}, {"width": "320"}, {"extra": 1}):
        with pytest.raises(RemoteError):
            security.parse({"type": "screenshot_request", "data": bad})
    assert security.parse({"type": "screenshot_request", "data": {"width": 320, "quality": 30, "frame": True}})[1] == {"width": 320, "quality": 30, "frame": True}
