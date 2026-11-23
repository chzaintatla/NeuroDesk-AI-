"""Remote desktop server: who may open, attach, signal and send events."""

import uuid

import pytest
from starlette.websockets import WebSocketDisconnect

from app.api.pairing import issue_device_token
from app.core.security import create_access_token, hash_password
from app.database.models import Device, User
from app.services import remote_session_service as rs


def _user(db):
    u = User(
        name="T", email=f"t_{uuid.uuid4().hex[:8]}@example.com", password=hash_password("Password@123"), is_verified=1
    )
    db.add(u)
    db.commit()
    return u


def _hdr(u):
    return {"Authorization": f"Bearer {create_access_token({'sub': u.email})}"}


def _pc(db, u):
    d = Device(user_id=u.id, device_name="Desk", os="Windows", status="online")
    db.add(d)
    db.commit()
    return d, issue_device_token(db, d)


@pytest.fixture(autouse=True)
def online(monkeypatch):
    from app.websocket.manager import manager

    monkeypatch.setattr(manager, "has_desktop", lambda _id: True)
    rs._sessions.clear()
    yield
    rs._sessions.clear()


def test_connect_needs_a_paired_pc_owned_by_the_user(client, db):
    u, other = _user(db), _user(db)
    unpaired = Device(user_id=u.id, device_name="x", os="Windows", status="online")
    db.add(unpaired)
    db.commit()
    assert client.post("/api/remote/connect", json={"device_id": unpaired.id}).status_code == 401
    assert (
        client.post("/api/remote/connect", json={"device_id": unpaired.id}, headers=_hdr(u)).json()["detail"]["code"]
        == "not_paired"
    )
    pc, _ = _pc(db, u)
    assert client.post("/api/remote/connect", json={"device_id": pc.id}, headers=_hdr(other)).status_code == 404


def test_attach_needs_the_pcs_own_credential(client, db):
    u = _user(db)
    pc, token = _pc(db, u)
    s = client.post("/api/remote/connect", json={"device_id": pc.id}, headers=_hdr(u)).json()
    body = {"session_id": s["session_id"]}
    assert client.post("/api/remote/attach", json=body, headers=_hdr(u)).status_code == 401  # a sign-in is not enough
    assert (
        client.post(
            "/api/remote/attach", json=body, headers={"X-Device-Id": str(pc.id), "X-Device-Token": "ndt_wrong"}
        ).status_code
        == 401
    )
    ok = client.post("/api/remote/attach", json=body, headers={"X-Device-Id": str(pc.id), "X-Device-Token": token})
    assert ok.status_code == 200 and ok.json()["code"] == s["code"] and ok.json()["session_token"] != s["session_token"]
    assert (
        client.post(
            "/api/remote/attach", json=body, headers={"X-Device-Id": str(pc.id), "X-Device-Token": token}
        ).status_code
        == 409
    )


def test_the_phones_own_id_reaches_only_the_pc_that_attaches(client, db):
    u = _user(db)
    pc, token = _pc(db, u)
    phone_id = "x" * 43
    s = client.post("/api/remote/connect", json={"device_id": pc.id, "phone_id": phone_id}, headers=_hdr(u)).json()
    assert phone_id not in str(s)  # the phone's answer never carries it back
    ok = client.post(
        "/api/remote/attach",
        json={"session_id": s["session_id"]},
        headers={"X-Device-Id": str(pc.id), "X-Device-Token": token},
    ).json()
    assert ok["phone_id"] == phone_id
    # an old phone sends none: the PC then simply asks
    rs._sessions.clear()
    s2 = client.post("/api/remote/connect", json={"device_id": pc.id}, headers=_hdr(u)).json()
    ok2 = client.post(
        "/api/remote/attach",
        json={"session_id": s2["session_id"]},
        headers={"X-Device-Id": str(pc.id), "X-Device-Token": token},
    ).json()
    assert ok2["phone_id"] == ""
    # a malformed id is refused, not stored
    rs._sessions.clear()
    assert (
        client.post("/api/remote/connect", json={"device_id": pc.id, "phone_id": "short"}, headers=_hdr(u)).status_code
        == 422
    )


def test_socket_rejects_wrong_tokens_and_validates_phone_events(client, db):
    u = _user(db)
    pc, token = _pc(db, u)
    s = client.post("/api/remote/connect", json={"device_id": pc.id}, headers=_hdr(u)).json()
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(s["ws_path"]) as ws:
            ws.send_json({"type": "auth", "token": "x" * 30})
            ws.receive_json()
    pc_side = client.post(
        "/api/remote/attach",
        json={"session_id": s["session_id"]},
        headers={"X-Device-Id": str(pc.id), "X-Device-Token": token},
    ).json()
    with client.websocket_connect(s["ws_path"]) as phone, client.websocket_connect(s["ws_path"]) as pcws:
        phone.send_json({"type": "auth", "token": s["session_token"]})
        assert phone.receive_json()["type"] == "ready"
        pcws.send_json({"type": "auth", "token": pc_side["session_token"]})
        assert pcws.receive_json()["data"]["side"] == "pc"
        phone.send_json({"type": "mouse_click", "data": {"x": 5, "y": 0}})  # invalid: never reaches the PC
        while True:
            m = phone.receive_json()
            if m["type"] == "result":
                break
        assert m["data"]["code"] == "bad_event"
        phone.send_json({"type": "mouse_click", "data": {"x": 0.5, "y": 0.5}, "id": "r1"})
        while True:
            m = pcws.receive_json()
            if m["type"] == "mouse_click":
                break
        assert m["data"] == {"x": 0.5, "y": 0.5}
        pcws.send_json({"type": "session_end", "data": {"reason": "denied", "message": "no"}})
        while True:
            m = phone.receive_json()
            if m["type"] == "session_end":
                break
        assert m["data"]["reason"] == "denied"
    assert not rs._sessions


def test_disconnect_and_revoke_end_the_session(client, db):
    u = _user(db)
    pc, _ = _pc(db, u)
    s = client.post("/api/remote/connect", json={"device_id": pc.id}, headers=_hdr(u)).json()
    other = _user(db)
    assert client.post("/api/remote/disconnect", json={"session_id": s["session_id"]}, headers=_hdr(other)).json() == {
        "ok": True
    }
    assert s["session_id"] in rs._sessions  # someone else's call did nothing
    assert client.post(f"/devices/{pc.id}/revoke", headers=_hdr(u)).status_code == 200
    assert s["session_id"] not in rs._sessions
    assert client.get(f"/api/remote/status?device_id={pc.id}", headers=_hdr(u)).json()["session"] is None
