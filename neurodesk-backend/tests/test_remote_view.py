"""Phase 12 Part B, the server side: who may open, see and control a remote view, what is accepted, and how it ends."""

import time

import pytest

from app.core.security import create_access_token, hash_password
from app.database.models import AuditLog, Device, User
from app.services import signaling_service as sig
from app.websocket.manager import manager

JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 200 + b"\xff\xd9"


@pytest.fixture(autouse=True)
def clean(monkeypatch):
    sig._active_sessions.clear()
    monkeypatch.setattr(manager, "has_desktop", lambda device_id: True)  # the PC's desktop app is connected
    yield
    sig._active_sessions.clear()


@pytest.fixture()
def other(db):
    u = User(name="o", email=f"rv_other_{time.time_ns()}@example.com", password=hash_password("x"), is_verified=1)
    db.add(u)
    db.commit()
    return {"Authorization": f"Bearer {create_access_token({'sub': u.email})}"}, u


def start(client, auth, device):
    r = client.post("/screen/stream/start", json={"device_id": device.id}, headers=auth)
    assert r.status_code == 200, r.text
    return r.json()["session_id"]


def test_start_returns_a_session_and_ice_servers_and_is_audited(client, auth, device, db, user):
    r = client.post("/screen/stream/start", json={"device_id": device.id}, headers=auth).json()
    assert (
        r["ok"]
        and r["session_id"].startswith("rv_")
        and r["target_window"] == "browser"
        and r["ice_servers"][0]["urls"].startswith("stun:")
    )
    db.expire_all()
    rows = db.query(AuditLog).filter(AuditLog.user_id == user.id, AuditLog.action == "remote_view_start").all()
    assert (
        len(rows) == 1 and rows[0].device_id == device.id and "browser" in rows[0].detail
    )  # the audit log really gets it


def test_only_the_owner_can_use_a_session(client, auth, device, other):
    sid = start(client, auth, device)
    h, _ = other
    assert client.get(f"/screen/stream/{sid}", headers=h).status_code == 404  # looks the same as no session
    assert client.get(f"/screen/stream/{sid}/frame", headers=h).status_code == 404
    assert (
        client.post(f"/screen/stream/{sid}/input", json={"action": "tap", "x": 0.5, "y": 0.5}, headers=h).status_code
        == 404
    )
    assert client.post(f"/screen/stream/{sid}/frame", content=JPEG, headers=h).status_code == 404
    assert client.get(f"/screen/stream/{sid}/input", headers=h).status_code == 404
    assert client.post("/screen/stream/stop", json={"session_id": sid}, headers=h).json()["ok"] is False
    assert client.get(f"/screen/stream/{sid}", headers=auth).status_code == 200  # the owner still has it
    # and nobody can open a view of someone else's PC
    other_pc = client.post("/screen/stream/start", json={"device_id": 999999}, headers=auth)
    assert other_pc.status_code == 404


def test_cannot_open_for_a_pc_that_is_not_yours(client, device, other):
    h, _ = other
    assert client.post("/screen/stream/start", json={"device_id": device.id}, headers=h).status_code == 404


def test_one_session_per_pc_and_offline_pc(client, auth, device, monkeypatch):
    start(client, auth, device)
    r = client.post("/screen/stream/start", json={"device_id": device.id}, headers=auth)
    assert r.status_code == 409 and r.json()["detail"]["code"] == "busy"
    sig._active_sessions.clear()
    monkeypatch.setattr(manager, "has_desktop", lambda device_id: False)
    r = client.post("/screen/stream/start", json={"device_id": device.id}, headers=auth)
    assert r.status_code == 409 and r.json()["detail"]["code"] == "pc_offline"


def test_only_a_browser_window_can_be_shared(client, auth, device):
    r = client.post("/screen/stream/start", json={"device_id": device.id, "target_window": "desktop"}, headers=auth)
    assert r.status_code == 400 and r.json()["detail"]["code"] == "unsupported"


def test_pictures_flow_from_the_pc_to_the_phone(client, auth, device):
    sid = start(client, auth, device)
    assert client.get(f"/screen/stream/{sid}/frame", headers=auth).status_code == 204  # nothing yet
    r = client.post(
        f"/screen/stream/{sid}/frame", content=JPEG, headers={**auth, "X-Frame-Width": "600", "X-Frame-Height": "400"}
    )
    assert r.json() == {"ok": True, "seq": 1}
    g = client.get(f"/screen/stream/{sid}/frame", headers=auth)
    assert g.status_code == 200 and g.content == JPEG and g.headers["content-type"] == "image/jpeg"
    assert g.headers["x-frame-seq"] == "1" and g.headers["x-frame-width"] == "600"
    assert client.get(f"/screen/stream/{sid}/frame?after=1", headers=auth).status_code == 204  # nothing newer
    client.post(f"/screen/stream/{sid}/frame", content=JPEG, headers=auth)
    assert client.get(f"/screen/stream/{sid}/frame?after=1", headers=auth).headers["x-frame-seq"] == "2"
    st = client.get(f"/screen/stream/{sid}", headers=auth).json()
    assert st["has_frame"] and st["frame_seq"] == 2


def test_bad_pictures_are_refused(client, auth, device):
    sid = start(client, auth, device)
    for body in (b"", b"not a jpeg", b"\xff\xd8\xff" + b"0" * (sig.MAX_FRAME_BYTES + 1)):
        r = client.post(f"/screen/stream/{sid}/frame", content=body, headers=auth)
        assert r.status_code == 400 and r.json()["detail"]["code"] == "bad_frame"


def test_taps_flow_from_the_phone_to_the_pc_once_each(client, auth, device):
    sid = start(client, auth, device)
    for body in (
        {"action": "tap", "x": 0.25, "y": 0.5},
        {"action": "scroll", "x": 0.5, "y": 0.5, "delta": -300},
        {"action": "text", "text": "hello"},
        {"action": "key", "key": "enter"},
        {"action": "long_press", "x": 0.1, "y": 0.9},
    ):
        assert client.post(f"/screen/stream/{sid}/input", json=body, headers=auth).json()["ok"]
    events = client.get(f"/screen/stream/{sid}/input", headers=auth).json()["events"]
    assert [e["action"] for e in events] == ["tap", "scroll", "text", "key", "long_press"]
    assert events[0] == {"action": "tap", "x": 0.25, "y": 0.5} and events[1]["delta"] == -300
    assert client.get(f"/screen/stream/{sid}/input", headers=auth).json()["events"] == []  # each event once


@pytest.mark.parametrize(
    "body",
    [
        {"action": "format_disk"},
        {"action": "tap", "x": 2, "y": 0.5},
        {"action": "tap", "x": -0.1, "y": 0.5},
        {"action": "tap", "x": "a", "y": 1},
        {"action": "text", "text": ""},
        {"action": "text", "text": "x" * 501},
        {"action": "key", "key": "alt+f4"},
        {"action": "key", "key": "ctrl+alt+delete"},
        {"action": "key"},
        {"action": "scroll", "x": 0.5, "y": 0.5, "delta": "lots"},
    ],
)
def test_bad_input_is_refused(client, auth, device, body):
    sid = start(client, auth, device)
    r = client.post(f"/screen/stream/{sid}/input", json=body, headers=auth)
    assert r.status_code in (400, 422), r.text  # refused by the schema or by the checks
    assert client.get(f"/screen/stream/{sid}/input", headers=auth).json()["events"] == []


def test_scroll_is_limited_and_the_queue_is_bounded(client, auth, device):
    sid = start(client, auth, device)
    client.post(
        f"/screen/stream/{sid}/input", json={"action": "scroll", "x": 0.5, "y": 0.5, "delta": 999999}, headers=auth
    )
    assert client.get(f"/screen/stream/{sid}/input", headers=auth).json()["events"][0]["delta"] == 1200
    for _ in range(sig.MAX_QUEUED_INPUTS + 50):
        client.post(f"/screen/stream/{sid}/input", json={"action": "tap", "x": 0.5, "y": 0.5}, headers=auth)
    assert len(client.get(f"/screen/stream/{sid}/input", headers=auth).json()["events"]) == sig.MAX_QUEUED_INPUTS


def test_stop_ends_it_for_everyone_and_is_audited(client, auth, device, db, user):
    sid = start(client, auth, device)
    client.post(f"/screen/stream/{sid}/frame", content=JPEG, headers=auth)
    assert client.post("/screen/stream/stop", json={"session_id": sid}, headers=auth).json()["ok"] is True
    for path in (f"/screen/stream/{sid}", f"/screen/stream/{sid}/frame", f"/screen/stream/{sid}/input"):
        assert client.get(path, headers=auth).status_code == 404
    assert (
        client.post(f"/screen/stream/{sid}/input", json={"action": "tap", "x": 0.5, "y": 0.5}, headers=auth).status_code
        == 404
    )
    db.expire_all()
    end = db.query(AuditLog).filter(AuditLog.user_id == user.id, AuditLog.action == "remote_view_end").first()
    assert end is not None and "user_stopped" in end.detail
    assert start(client, auth, device)  # the PC can be shared again


def test_idle_sessions_expire_and_are_swept(client, auth, device, db, user, monkeypatch):
    sid = start(client, auth, device)
    s = sig._active_sessions[sid]
    s.last_activity_at -= sig.SESSION_IDLE_TIMEOUT_SECONDS + 5
    assert client.get(f"/screen/stream/{sid}", headers=auth).status_code == 410
    assert (
        client.post(f"/screen/stream/{sid}/input", json={"action": "tap", "x": 0.5, "y": 0.5}, headers=auth).status_code
        == 410
    )
    assert sig.sweep_expired_sessions(db) == 1 and sid not in sig._active_sessions
    db.expire_all()
    end = db.query(AuditLog).filter(AuditLog.user_id == user.id, AuditLog.action == "remote_view_end").first()
    assert end is not None and "idle_timeout" in end.detail
    assert start(client, auth, device)


def test_activity_keeps_a_session_alive_but_pictures_alone_do_not(client, auth, device):
    sid = start(client, auth, device)
    s = sig._active_sessions[sid]
    s.last_activity_at -= 600
    client.post(f"/screen/stream/{sid}/frame", content=JPEG, headers=auth)  # the PC sending pictures is not "use"
    assert time.time() - s.last_activity_at > 590
    client.get(f"/screen/stream/{sid}/frame", headers=auth)  # the phone looking is
    assert time.time() - s.last_activity_at < 5


def test_signalling_is_for_the_owner_only(client, auth, device, other):
    sid = start(client, auth, device)
    ok = client.post(
        "/screen/stream/signal", json={"session_id": sid, "signal_type": "offer", "data": {"sdp": "v=0"}}, headers=auth
    )
    assert ok.status_code == 200 and sig._active_sessions[sid].offer_sdp == "v=0"
    h, _ = other
    assert (
        client.post(
            "/screen/stream/signal",
            json={"session_id": sid, "signal_type": "offer", "data": {"sdp": "evil"}},
            headers=h,
        ).status_code
        == 400
    )
    assert (
        client.post(
            "/screen/stream/signal", json={"session_id": sid, "signal_type": "bogus", "data": {}}, headers=auth
        ).status_code
        == 400
    )
    assert sig._active_sessions[sid].offer_sdp == "v=0"


def test_ice_servers_include_turn_when_configured(monkeypatch):
    base = sig.get_ice_servers()
    assert all(s["urls"].startswith("stun:") for s in base)
    monkeypatch.setattr(
        sig.settings, "TURN_URLS", "turn:turn.example.com:3478?transport=udp, turns:turn.example.com:5349"
    )
    monkeypatch.setattr(sig.settings, "TURN_USERNAME", "u")
    monkeypatch.setattr(sig.settings, "TURN_CREDENTIAL", "p")
    fixed = sig.get_ice_servers()[-1]
    assert (
        fixed["urls"] == ["turn:turn.example.com:3478?transport=udp", "turns:turn.example.com:5349"]
        and fixed["username"] == "u"
        and fixed["credential"] == "p"
    )
    monkeypatch.setattr(sig.settings, "TURN_SHARED_SECRET", "s3cret")
    timed = sig.get_ice_servers()[-1]
    assert (
        timed["username"].endswith(":neurodesk")
        and int(timed["username"].split(":")[0]) > time.time()
        and timed["credential"] != "p"
    )
    monkeypatch.setattr(sig.settings, "TURN_URLS", None)
    assert all(s["urls"].startswith("stun:") for s in sig.get_ice_servers())


def test_the_pc_is_told_to_start_and_stop(client, auth, device, monkeypatch):
    sent = []

    async def fake_send(message, device_id):
        sent.append((message["type"], device_id, message["payload"].get("session_id")))

    monkeypatch.setattr(manager, "send_to_device", fake_send)
    sid = start(client, auth, device)
    client.post("/screen/stream/stop", json={"session_id": sid}, headers=auth)
    assert sent == [("remote_view.start", device.id, sid), ("remote_view.stop", device.id, sid)]


def test_browser_keys_for_back_reload_and_zoom(client, auth, device):
    sid = start(client, auth, device)
    for key in ("alt+left", "alt+right", "f5", "ctrl+=", "ctrl+-", "ctrl+0", "ctrl+l"):
        assert client.post(f"/screen/stream/{sid}/input", json={"action": "key", "key": key}, headers=auth).json()[
            "ok"
        ], key
    assert [e["key"] for e in client.get(f"/screen/stream/{sid}/input", headers=auth).json()["events"]] == [
        "alt+left",
        "alt+right",
        "f5",
        "ctrl+=",
        "ctrl+-",
        "ctrl+0",
        "ctrl+l",
    ]
    assert (
        client.post(f"/screen/stream/{sid}/input", json={"action": "key", "key": "alt+f4"}, headers=auth).status_code
        == 400
    )


def test_quality_and_phone_view_settings_reach_the_pc(client, auth, device, other):
    sid = start(client, auth, device)
    first = client.get(f"/screen/stream/{sid}/input", headers=auth).json()["settings"]
    assert first["quality"] == "normal" and first["max_width"] == 720 and first["mobile_view"] is False
    r = client.post(f"/screen/stream/{sid}/settings", json={"quality": "low", "mobile_view": True}, headers=auth).json()
    assert (
        r["settings"]["quality"] == "low" and r["settings"]["max_width"] == 480 and r["settings"]["jpeg_quality"] == 45
    )
    polled = client.get(f"/screen/stream/{sid}/input", headers=auth).json()["settings"]
    assert polled["mobile_view"] is True and polled["max_width"] == 480
    assert client.post(f"/screen/stream/{sid}/settings", json={"quality": "ultra"}, headers=auth).status_code == 400
    h, _ = other
    assert client.post(f"/screen/stream/{sid}/settings", json={"quality": "high"}, headers=h).status_code == 404


# ---------------------------------------------------------------- WebRTC signalling mailboxes


def _signal(client, auth, sid, role, kind, data):
    return client.post(
        "/screen/stream/signal", json={"session_id": sid, "signal_type": kind, "data": data, "role": role}, headers=auth
    )


def _read(client, auth, sid, role, after=0):
    r = client.get(f"/screen/stream/{sid}/signals", params={"role": role, "after": after}, headers=auth)
    assert r.status_code == 200, r.text
    return r.json()


def test_an_offer_goes_to_the_pc_and_the_answer_comes_back_to_the_phone(client, auth, device):
    sid = start(client, auth, device)
    assert _signal(client, auth, sid, "phone", "offer", {"sdp": "v=0 offer"}).status_code == 200
    got = _read(client, auth, sid, "pc")
    assert [s["type"] for s in got["signals"]] == ["offer"] and got["signals"][0]["data"]["sdp"] == "v=0 offer"
    assert got["ice_servers"][0]["urls"].startswith("stun:")  # the PC takes the same servers as the phone
    assert _read(client, auth, sid, "phone")["signals"] == []  # not echoed to the sender
    _signal(client, auth, sid, "pc", "answer", {"sdp": "v=0 answer"})
    back = _read(client, auth, sid, "phone")["signals"]
    assert [s["type"] for s in back] == ["answer"] and back[0]["data"]["sdp"] == "v=0 answer"


def test_each_reader_asks_for_what_is_newer_than_it_has_seen(client, auth, device):
    sid = start(client, auth, device)
    for i in range(3):
        _signal(
            client,
            auth,
            sid,
            "phone",
            "ice_candidate",
            {"candidate": f"candidate:{i} 1 udp 1 10.0.0.{i} 5000 typ host", "sdpMid": "0", "sdpMLineIndex": 0},
        )
    first = _read(client, auth, sid, "pc")["signals"]
    assert [s["seq"] for s in first] == [1, 2, 3]
    assert _read(client, auth, sid, "pc", after=first[-1]["seq"])["signals"] == []
    _signal(client, auth, sid, "phone", "ice_candidate", {"candidate": "candidate:9 1 udp 1 10.0.0.9 5000 typ host"})
    assert [s["seq"] for s in _read(client, auth, sid, "pc", after=3)["signals"]] == [4]


def test_signals_are_for_the_owner_and_known_sides_only(client, auth, device, other):
    sid = start(client, auth, device)
    h, _ = other
    assert (
        _signal(client, h, sid, "phone", "offer", {"sdp": "x"}).status_code == 400
    )  # someone else's session: not found
    assert client.get(f"/screen/stream/{sid}/signals", params={"role": "pc"}, headers=h).status_code == 404
    assert client.get(f"/screen/stream/{sid}/signals", params={"role": "robot"}, headers=auth).status_code == 400
    assert _signal(client, auth, sid, "robot", "offer", {"sdp": "x"}).status_code == 400
    assert _signal(client, auth, sid, "phone", "dance", {}).status_code == 400


def test_signal_sizes_and_count_are_bounded(client, auth, device):
    sid = start(client, auth, device)
    _signal(client, auth, sid, "phone", "offer", {"sdp": "a" * 50000})
    assert len(_read(client, auth, sid, "pc")["signals"][0]["data"]["sdp"]) == 20000
    for i in range(sig.MAX_SIGNALS + 20):
        _signal(client, auth, sid, "phone", "ice_candidate", {"candidate": "c" * 5000})
    got = _read(client, auth, sid, "pc")["signals"]
    assert len(got) <= sig.MAX_SIGNALS and all(
        len(s["data"]["candidate"]) <= 1000 for s in got if s["type"] == "ice_candidate"
    )
