"""Phase 12 Part B, the PC side: pictures of one browser window and real input into it, with the safety rules. The real-window
tests open a throwaway Chrome (and need a desktop session)."""
import base64
import io
import os
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import pytest

from agent.services import remote_view as rv, stop_control

CHROME = r"C:\Program Files\Google\Chrome\Application\chrome.exe"
PAGE = Path(__file__).parent / "fixtures" / "remote_view_page.html"


@pytest.fixture(autouse=True)
def clean():
    rv.stop_stream_session(reason="test")
    stop_control.resume()
    yield
    rv.stop_stream_session(reason="test")
    stop_control.resume()


# ---------------------------------------------------------------- rules that need no window

def test_tap_position_maps_into_the_window():
    assert rv.to_screen_point((100, 50), (800, 600), 0, 0) == (100, 50)
    assert rv.to_screen_point((100, 50), (800, 600), 1, 1) == (100 + 799, 50 + 599)
    assert rv.to_screen_point((100, 50), (800, 600), 0.5, 0.5) == (100 + 400, 50 + 300)
    assert rv.to_screen_point((0, 0), (800, 600), -3, 9) == (0, 599)          # off the picture: held at its edge


def test_nothing_is_captured_or_typed_without_a_session():
    assert rv.capture_frame()["code"] == "no_session"
    r = rv.inject_input(12345, "tap", 0.5, 0.5)
    assert not r["ok"] and r["code"] == "no_session"
    assert rv.stream_status()["active"] is False


def test_only_browser_windows_can_be_shared():
    from agent.services import app_inventory as ai
    before = {w["hwnd"] for w in ai.window_list() if w["process"].lower() == "notepad.exe"}
    p = subprocess.Popen(["notepad.exe"])
    hwnd = None
    try:
        for _ in range(40):
            new = {w["hwnd"] for w in ai.window_list() if w["process"].lower() == "notepad.exe"} - before
            if new:
                hwnd = next(iter(new))
                break
            time.sleep(0.25)
        assert hwnd
        r = rv.start_stream_session("s1", hwnd=hwnd)
        assert not r["ok"] and r["code"] == "no_browser"                       # a text editor is not a browser
        assert not rv.is_browser_window(hwnd)
        assert not rv.set_mobile_mode(hwnd, True)["ok"]
    finally:
        if hwnd:
            ai.window_action(hwnd, 0, "close")                                  # only the one this test opened
        subprocess.run(["taskkill", "/F", "/PID", str(p.pid)], capture_output=True)


def test_emergency_stop_refuses_a_new_session_and_input():
    stop_control.request_stop()
    assert rv.start_stream_session("s2")["code"] == "stopped"
    assert rv.inject_input(1, "tap")["code"] == "stopped"


def test_unknown_target_is_refused():
    assert rv.start_stream_session("s3", target_name="desktop")["code"] == "unsupported"


# ---------------------------------------------------------------- a real browser window

@pytest.fixture()
def chrome():
    if not os.path.exists(CHROME):
        pytest.skip("Chrome is needed")
    from agent.services import app_inventory as ai
    ours = re.compile(r"^(rv start|c\d+ t\d+ r\d+ d\d+ s\d+ x\[)")             # the titles only this test's page has
    already = {w["hwnd"] for w in ai.window_list() if w["process"].lower() == "chrome.exe"}  # the user's own Chrome windows: never touched
    profile = tempfile.mkdtemp(prefix="nd-rv-")
    proc = subprocess.Popen([CHROME, f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check", "--window-position=20,20",
                             "--window-size=900,700", "--new-window", PAGE.as_uri()], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        hwnd = None
        for _ in range(60):
            hits = [w for w in ai.window_list() if w["process"].lower() == "chrome.exe" and w["hwnd"] not in already and ours.match(w["title"])]
            if hits:
                hwnd = hits[0]["hwnd"]
                break
            time.sleep(0.5)
        if not hwnd:
            pytest.skip("the Chrome window did not appear (a desktop session is needed)")
        time.sleep(1.0)
        yield hwnd
    finally:
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)], capture_output=True)
        time.sleep(0.5)
        shutil.rmtree(profile, ignore_errors=True)


def _title(hwnd):
    return rv.stream_status().get("window_title", "")


def test_session_pictures_and_input(chrome):
    r = rv.start_stream_session("rv_test", hwnd=chrome)
    assert r["ok"] and r["banner_active"] and rv.stream_status()["active"]
    assert rv.start_stream_session("other")["code"] == "busy"                  # one session at a time

    f = rv.capture_frame(max_width=600, quality=50)
    assert f["ok"] and f["width"] == 600 and f["height"] > 100 and f["source_width"] > 600
    from PIL import Image
    img = Image.open(io.BytesIO(base64.b64decode(f["image_base64"])))
    assert img.format == "JPEG" and img.size == (f["width"], f["height"])
    px = img.convert("RGB").resize((20, 20)).getdata()
    assert len(set(px)) > 3, "the picture is blank"                           # the page has a blue button, text, a grey area
    assert any(abs(r_ - 79) < 40 and abs(g - 70) < 40 and abs(b - 229) < 40 for r_, g, b in px), "the blue button is not in the picture"

    # a tap on the picture's button is a real click in the page (trusted)
    res = rv.inject_input(999, "tap", 0.5, 0.15)                              # the hwnd argument is ignored
    assert res["ok"], res
    time.sleep(0.5)
    assert " t1 " in _title(chrome), _title(chrome)                     # one click, and it was a trusted (real) one

    assert rv.inject_input(0, "right_click", 0.5, 0.15)["ok"]
    time.sleep(0.4)
    assert " r1 " in _title(chrome), _title(chrome)

    # typing goes into the field the phone tapped
    assert rv.inject_input(0, "key", key="tab")["ok"]                          # the button has focus after the tap: Tab moves to the field
    assert rv.inject_input(0, "text", text="hello اردو")["ok"]
    time.sleep(0.5)
    assert "x[hello اردو]" in _title(chrome), _title(chrome)

    assert rv.inject_input(0, "scroll", 0.5, 0.6, delta=-480)["ok"]
    time.sleep(0.5)
    assert " s0 " not in _title(chrome), _title(chrome)                      # the page moved

    assert rv.inject_input(0, "key", key="format_c")["code"] == "bad_args"
    assert rv.inject_input(0, "text", text="x" * 501)["code"] == "too_long"
    assert rv.inject_input(0, "swipe")["code"] == "bad_args"

    st = rv.stream_status()
    assert st["active"] and st["window_title"] and st["idle_limit_seconds"] == 900
    assert rv.stop_stream_session("wrong")["code"] == "unknown_session"
    assert rv.stop_stream_session("rv_test")["ok"]
    assert rv.capture_frame()["code"] == "no_session" and rv.inject_input(0, "tap")["code"] == "no_session"   # nothing after it ends


def test_session_ends_by_itself_when_idle(chrome, monkeypatch):
    monkeypatch.setattr(rv, "IDLE_TIMEOUT_SECONDS", 1)
    assert rv.start_stream_session("rv_idle", hwnd=chrome)["ok"]
    time.sleep(3.5)                                                           # the watchdog ends it, nobody had to ask
    st = rv.stream_status()
    assert st["active"] is False and st["ended_reason"] == "idle_timeout" and st["banner_active"] is False


def test_emergency_stop_ends_a_running_session(chrome):
    assert rv.start_stream_session("rv_stop", hwnd=chrome)["ok"]
    stop_control.request_stop()
    time.sleep(3)
    st = rv.stream_status()
    assert st["active"] is False and st["ended_reason"] == "emergency_stop"


def test_mobile_mode_narrows_and_restores_the_window(chrome):
    before = rv.get_window_rect(chrome)
    r = rv.set_mobile_mode(chrome, True, 420)
    assert r["ok"] and r["mode"] == "mobile"
    assert rv.get_window_rect(chrome)[2] == r["width"] < before[2]          # narrower; Chrome keeps a minimum width, so the real one is reported
    assert r["requested_width"] == 420
    assert rv.set_mobile_mode(chrome, False)["ok"]
    assert rv.get_window_rect(chrome)[2] == before[2]


# ---------------------------------------------------------------- direct video connection (WebRTC)

def test_a_direct_connection_is_refused_without_an_open_session_or_during_emergency_stop():
    import asyncio
    rtc = pytest.importorskip("agent.services.rtc_view")
    if not rtc.AVAILABLE:
        pytest.skip("aiortc is not installed")
    r = asyncio.run(rtc.accept_offer("nope", "v=0\r\n"))
    assert not r["ok"] and r["code"] == "no_session"
    stop_control.request_stop()
    r = asyncio.run(rtc.accept_offer("nope", "v=0\r\n"))
    assert r["code"] == "stopped"


def test_the_data_channel_takes_only_the_input_the_relay_takes():
    from agent.services import rtc_view as rtc
    assert rtc.clean_input({"action": "tap", "x": 0.3, "y": 0.7}) == {"action": "tap", "x": 0.3, "y": 0.7}
    assert rtc.clean_input({"action": "scroll", "x": 0.5, "y": 0.5, "delta": 99999})["delta"] == 1200
    assert rtc.clean_input({"action": "text", "text": "hello اردو"})["text"] == "hello اردو"
    assert rtc.clean_input({"action": "key", "key": "Enter"}) == {"action": "key", "key": "enter"}
    for bad in (None, "tap", [], {"action": "shell"}, {"action": "tap", "x": 2, "y": 0}, {"action": "tap", "x": "a"}, {"action": "text", "text": ""},
                {"action": "text", "text": "x" * 501}, {"action": "scroll", "x": 0.5, "y": 0.5, "delta": "far"}):
        assert rtc.clean_input(bad) is None, bad


def test_a_direct_connection_carries_the_window_and_the_phones_input(chrome):
    import asyncio
    import json
    rtc = pytest.importorskip("agent.services.rtc_view")
    if not rtc.AVAILABLE:
        pytest.skip("aiortc is not installed")
    from aiortc import RTCPeerConnection, RTCSessionDescription

    async def go():
        assert rv.start_stream_session("rv_rtc", hwnd=chrome)["ok"]
        phone = RTCPeerConnection()                                   # the phone's side: wants one video, opens the "input" channel
        phone.addTransceiver("video", direction="recvonly")
        chan = phone.createDataChannel("input")
        frames, enough = [], asyncio.Event()

        @phone.on("track")
        def on_track(track):
            async def pull():
                while len(frames) < 6:
                    frames.append(await track.recv())
                enough.set()
            asyncio.ensure_future(pull())

        await phone.setLocalDescription(await phone.createOffer())
        answer = await rtc.accept_offer("rv_rtc", phone.localDescription.sdp, [])
        assert answer["ok"] and answer["type"] == "answer", answer
        await phone.setRemoteDescription(RTCSessionDescription(sdp=answer["sdp"], type="answer"))
        await asyncio.wait_for(enough.wait(), 40)

        img = frames[-1].to_image()                                   # the window, as the phone received it
        assert img.width > 300 and img.width % 2 == 0
        px = list(img.convert("RGB").resize((20, 20)).getdata())
        assert len(set(px)) > 3, "the video is blank"
        assert any(abs(r_ - 79) < 80 and abs(g - 70) < 80 and abs(b - 229) < 80 for r_, g, b in px), "the blue button is not in the video"

        for _ in range(100):
            if chan.readyState == "open":
                break
            await asyncio.sleep(0.1)
        assert chan.readyState == "open"
        chan.send(json.dumps({"action": "tap", "x": 0.5, "y": 0.15}))     # a real click in the page, sent through the channel
        chan.send("not json")
        chan.send(json.dumps({"action": "shell", "text": "calc"}))         # not an input: ignored
        await asyncio.sleep(1.5)
        assert " t1 " in _title(chrome), _title(chrome)
        st = rv.stream_status()
        assert st["rtc_connected"] is True and st["rtc_frames"] >= 6 and st["rtc_inputs"] == 1, st

        rv.stop_stream_session("rv_rtc")                                  # the session ends: the video stops and the peer is closed
        for _ in range(40):
            if not rtc.is_connected("rv_rtc") and "rv_rtc" not in rtc._peers:
                break
            await asyncio.sleep(0.25)
        assert "rv_rtc" not in rtc._peers
        await phone.close()

    asyncio.run(go())
