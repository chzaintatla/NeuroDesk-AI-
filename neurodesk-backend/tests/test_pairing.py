"""Secure QR pairing: one-time, expiring codes; same-account claim; approval; a device credential that is
delivered once, works on the WebSocket, rotates and can be revoked."""

from datetime import datetime, timedelta

import pytest
from starlette.websockets import WebSocketDisconnect

from app.core.security import create_access_token, hash_password
from app.database.models import PairingRequest, User


def _create(client, auth, device):
    r = client.post("/pairing/requests", json={"device_id": device.id}, headers=auth)
    assert r.status_code == 201, r.text
    return r.json()


def _pair(client, auth, device):
    req = _create(client, auth, device)
    assert (
        client.post(
            "/pairing/claim", json={"pairing_id": req["pairing_id"], "code": req["code"]}, headers=auth
        ).status_code
        == 200
    )
    assert client.post(f"/pairing/requests/{req['pairing_id']}/approve", headers=auth).status_code == 200
    out = client.get(f"/pairing/requests/{req['pairing_id']}", headers=auth).json()
    return req, out


def test_full_pairing_flow_delivers_token_once(client, auth, device, db):
    req = _create(client, auth, device)
    assert req["code"] and "token" not in req
    claim = client.post(
        "/pairing/claim", json={"pairing_id": req["pairing_id"], "code": req["code"]}, headers=auth
    ).json()
    assert claim["device"]["name"] == "DESKTOP-TEST"
    assert client.get(f"/pairing/requests/{req['pairing_id']}", headers=auth).json()["status"] == "claimed"
    client.post(f"/pairing/requests/{req['pairing_id']}/approve", headers=auth)

    first = client.get(f"/pairing/requests/{req['pairing_id']}", headers=auth).json()
    assert first["device_token"].startswith("ndt_")
    second = client.get(f"/pairing/requests/{req['pairing_id']}", headers=auth).json()
    assert "device_token" not in second and second["status"] == "delivered"
    db.expire_all()
    row = db.query(PairingRequest).get(req["pairing_id"])
    assert row.issued_token is None and first["device_token"] not in (row.code_hash or "")
    db.refresh(device)
    assert device.token_hash and first["device_token"] not in device.token_hash


def test_code_is_one_time(client, auth, device):
    req = _create(client, auth, device)
    body = {"pairing_id": req["pairing_id"], "code": req["code"]}
    assert client.post("/pairing/claim", json=body, headers=auth).status_code == 200
    assert client.post("/pairing/claim", json=body, headers=auth).status_code == 410


def test_wrong_code_and_attempt_limit(client, auth, device):
    req = _create(client, auth, device)
    bad = {"pairing_id": req["pairing_id"], "code": "guess"}
    for _ in range(5):
        assert client.post("/pairing/claim", json=bad, headers=auth).status_code == 403
    # even the right code is refused once the limit was hit
    assert client.post("/pairing/claim", json={**bad, "code": req["code"]}, headers=auth).status_code == 410


def test_expired_code_is_refused(client, auth, device, db):
    req = _create(client, auth, device)
    db.query(PairingRequest).filter(PairingRequest.id == req["pairing_id"]).update(
        {"expires_at": datetime.utcnow() - timedelta(seconds=1)}
    )
    db.commit()
    r = client.post("/pairing/claim", json={"pairing_id": req["pairing_id"], "code": req["code"]}, headers=auth)
    assert r.status_code == 410 and "expired" in r.json()["detail"]


def test_new_code_replaces_old(client, auth, device):
    old = _create(client, auth, device)
    _create(client, auth, device)
    assert (
        client.post(
            "/pairing/claim", json={"pairing_id": old["pairing_id"], "code": old["code"]}, headers=auth
        ).status_code
        == 410
    )


def test_other_account_cannot_claim(client, auth, device, db):
    req = _create(client, auth, device)
    other = User(name="o", email="pair_other@example.com", password=hash_password("x"), is_verified=1)
    db.add(other)
    db.commit()
    h = {"Authorization": f"Bearer {create_access_token({'sub': other.email})}"}
    assert (
        client.post(
            "/pairing/claim", json={"pairing_id": req["pairing_id"], "code": req["code"]}, headers=h
        ).status_code
        == 403
    )
    # and the spent code cannot be used afterwards by anyone
    assert (
        client.post(
            "/pairing/claim", json={"pairing_id": req["pairing_id"], "code": req["code"]}, headers=auth
        ).status_code
        == 410
    )


def test_approve_requires_claim(client, auth, device):
    req = _create(client, auth, device)
    assert client.post(f"/pairing/requests/{req['pairing_id']}/approve", headers=auth).status_code == 409


def test_device_token_on_websocket_rotate_and_revoke(client, auth, device):
    _, out = _pair(client, auth, device)
    token = out["device_token"]
    with client.websocket_connect(f"/ws/{device.id}?device_token={token}&client=desktop") as ws:
        assert ws.receive_json()["type"] == "device.status"  # connecting announces the PC's status
        ws.send_json({"type": "heartbeat", "payload": {}})
        assert ws.receive_json()["type"] == "heartbeat"
    # the token only opens its own PC
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(f"/ws/{device.id + 999}?device_token={token}&client=desktop") as ws:
            ws.receive_json()

    new = client.post(f"/devices/{device.id}/rotate-token", headers=auth).json()["device_token"]
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(f"/ws/{device.id}?device_token={token}&client=desktop") as ws:
            ws.receive_json()

    assert client.post(f"/devices/{device.id}/revoke", headers=auth).json()["status"] == "revoked"
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(f"/ws/{device.id}?device_token={new}&client=desktop") as ws:
            ws.receive_json()
    assert client.post(f"/devices/{device.id}/rotate-token", headers=auth).status_code == 409


def test_manual_short_code_pairs_and_is_one_time(client, auth, device):
    req = _create(client, auth, device)
    import re

    assert re.fullmatch(r"[A-Z2-9]{4}-[A-Z2-9]{4}", req["short_code"])
    typed = req["short_code"].lower().replace("-", " ")  # typed any way: case, dash or space
    r = client.post("/pairing/claim-code", json={"short_code": typed}, headers=auth)
    assert r.status_code == 200 and r.json()["device"]["id"] == device.id
    assert client.post(f"/pairing/requests/{req['pairing_id']}/approve", headers=auth).status_code == 200
    assert (
        client.post("/pairing/claim-code", json={"short_code": req["short_code"]}, headers=auth).status_code == 403
    )  # used


def test_manual_short_code_cannot_be_guessed(client, auth, device):
    req = _create(client, auth, device)
    for _ in range(5):
        assert client.post("/pairing/claim-code", json={"short_code": "AAAA-AAAA"}, headers=auth).status_code == 403
    # five wrong tries spend the code, even the right one no longer works
    assert client.post("/pairing/claim-code", json={"short_code": req["short_code"]}, headers=auth).status_code == 403


def test_new_code_replaces_old_short_code(client, auth, device):
    old = _create(client, auth, device)
    _create(client, auth, device)
    assert client.post("/pairing/claim-code", json={"short_code": old["short_code"]}, headers=auth).status_code == 403
