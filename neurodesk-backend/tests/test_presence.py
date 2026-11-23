"""PC status in every condition: online, locked (tasks wait, then run on unlock), offline (switched off,
asleep, app closed, dead connection), revoked; and results reported with the PC's own credential."""

from datetime import datetime, timedelta

from app.database.models import Command, Device
from app.security import permission_service
from app.services import device_state_service, presence_service


def _status(client, auth, device):
    return client.get(f"/devices/{device.id}", headers=auth).json()["status"]


def _drain_until(ws, kind):
    while True:
        msg = ws.receive_json()
        if msg["type"] == kind:
            return msg


def _allow_all(db, user):
    for cat in permission_service.CATEGORIES:
        permission_service.set_mode(db, user.id, cat, "always_allow")


def test_online_offline_follows_the_connection(client, auth, token, device):
    assert _status(client, auth, device) == "offline"  # registered, but nothing connected
    with client.websocket_connect(f"/ws/{device.id}?token={token}&client=desktop") as ws:
        assert _drain_until(ws, "device.status")["payload"]["status"] == "online"
        assert _status(client, auth, device) == "online"
    assert _status(client, auth, device) == "offline"  # app closed / PC off / asleep


def test_a_client_cannot_claim_online(client, auth, device):
    client.put(f"/devices/{device.id}", json={"status": "online"}, headers=auth)
    assert _status(client, auth, device) == "offline"


def test_silent_connection_goes_stale(client, auth, token, device, db):
    with client.websocket_connect(f"/ws/{device.id}?token={token}&client=desktop") as ws:
        _drain_until(ws, "device.status")
        db.query(Device).filter(Device.id == device.id).update({"last_seen": datetime.utcnow() - timedelta(minutes=5)})
        db.commit()
        assert _status(client, auth, device) == "offline"
        ws.send_json({"type": "heartbeat", "payload": {}})
        _drain_until(ws, "heartbeat")
        assert _status(client, auth, device) == "online"


def test_locked_pc_holds_tasks_until_unlocked(client, auth, token, device, db, user):
    _allow_all(db, user)
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    with client.websocket_connect(f"/ws/{device.id}?token={token}&client=desktop") as ws:
        _drain_until(ws, "device.status")
        ws.send_json({"type": "device.state", "payload": {"state": {"session": "locked"}}})
        assert _drain_until(ws, "device.status")["payload"]["status"] == "locked"
        assert _status(client, auth, device) == "locked"

        r = client.post(
            f"/conversations/{conv}/messages", json={"content": "Open VS Code", "device_id": device.id}, headers=auth
        ).json()
        cid = r["command"]["id"]
        queued = _drain_until(ws, "task.result")["payload"]
        assert queued["status"] == "queued" and "locked" in queued["output"]
        db.expire_all()
        assert db.query(Command).get(cid).status == "pending"  # held, not sent

        ws.send_json({"type": "device.state", "payload": {"state": {"session": "unlocked"}}})
        sent = _drain_until(ws, "task.execute")
        assert sent["payload"]["command_id"] == cid
        assert _status(client, auth, device) == "online"


def test_status_report_with_device_token(client, auth, device, db, user):
    req = client.post("/pairing/requests", json={"device_id": device.id}, headers=auth).json()
    client.post("/pairing/claim", json={"pairing_id": req["pairing_id"], "code": req["code"]}, headers=auth)
    client.post(f"/pairing/requests/{req['pairing_id']}/approve", headers=auth)
    tok = client.get(f"/pairing/requests/{req['pairing_id']}", headers=auth).json()["device_token"]
    cmd = Command(user_id=user.id, device_id=device.id, command="x", status="running", execution_plan="{}")
    other = Command(user_id=user.id, device_id=device.id + 1000, command="y", status="running", execution_plan="{}")
    db.add_all([cmd, other])
    db.commit()
    h = {"X-Device-Token": tok, "X-Device-Id": str(device.id)}
    assert (
        client.put(f"/commands/{cmd.id}/status", json={"status": "completed", "output": "ok"}, headers=h).status_code
        == 200
    )
    # its own tasks only, and a wrong token is refused
    assert client.put(f"/commands/{other.id}/status", json={"status": "completed"}, headers=h).status_code == 404
    bad = {"X-Device-Token": "ndt_wrong", "X-Device-Id": str(device.id)}
    assert client.put(f"/commands/{cmd.id}/status", json={"status": "failed"}, headers=bad).status_code == 401


def test_revoked_status(client, auth, device):
    client.post(f"/devices/{device.id}/revoke", headers=auth)
    assert _status(client, auth, device) == "revoked"
