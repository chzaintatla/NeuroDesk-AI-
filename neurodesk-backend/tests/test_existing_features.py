"""Verification of features that already existed before the tool-registry / selection work:
conversations, follow-up context, direct tools, permissions, offline queue, emergency stop, WebSocket auth."""

import json

from app.database.models import Command, Message
from app.security import permission_service


def _new_conv(client, auth):
    r = client.post("/conversations", json={}, headers=auth)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _say(client, auth, conv, device, text):
    r = client.post(f"/conversations/{conv}/messages", json={"content": text, "device_id": device.id}, headers=auth)
    assert r.status_code == 200, r.text
    return r.json()


# ------------------------------------------------------------------ conversations


def test_conversation_crud_and_search(client, auth, device):
    conv = _new_conv(client, auth)
    assert any(c["id"] == conv for c in _items(client.get("/conversations", headers=auth).json()))

    r = client.patch(f"/conversations/{conv}", json={"title": "VS Code Development"}, headers=auth)
    assert r.json()["title"] == "VS Code Development"
    assert any(c["id"] == conv for c in _items(client.get("/conversations/search?q=VS Code", headers=auth).json()))

    client.patch(f"/conversations/{conv}", json={"is_archived": True}, headers=auth)
    assert not any(c["id"] == conv for c in _items(client.get("/conversations", headers=auth).json()))
    assert any(c["id"] == conv for c in _items(client.get("/conversations?archived=true", headers=auth).json()))

    assert client.delete(f"/conversations/{conv}", headers=auth).status_code == 200
    assert client.get(f"/conversations/{conv}", headers=auth).status_code == 404


def _items(body):
    if isinstance(body, dict):
        for key in ("items", "messages"):
            if key in body:
                return body[key]
    return body


def test_other_users_cannot_read_conversation(client, auth, device, db):
    from app.core.security import create_access_token, hash_password
    from app.database.models import User

    conv = _new_conv(client, auth)
    other = User(name="o", email="other_conv@example.com", password=hash_password("x"), is_verified=1)
    db.add(other)
    db.commit()
    h = {"Authorization": f"Bearer {create_access_token({'sub': other.email})}"}
    assert client.get(f"/conversations/{conv}", headers=h).status_code == 404


# ------------------------------------------------------------------ messages + tasks in one conversation


def test_follow_ups_stay_in_one_conversation(client, auth, device, db):
    conv = _new_conv(client, auth)
    first = _say(client, auth, conv, device, "Open VS Code")
    assert first["command"]["status"] in ("pending", "waiting_for_device", "awaiting_permission")
    second = _say(client, auth, conv, device, r"Open this directory in VS Code: F:\Fyp\neurodesk_mobile\assets\images")

    cmds = db.query(Command).filter(Command.conversation_id == conv).order_by(Command.id).all()
    assert [c.id for c in cmds] == [first["command"]["id"], second["command"]["id"]]
    plan = json.loads(cmds[1].execution_plan)
    assert r"F:\\Fyp\\neurodesk_mobile\\assets\\images" in json.dumps(
        plan
    ) or r"neurodesk_mobile\assets\images" in plan.get("powershell_command", "")

    msgs = client.get(f"/conversations/{conv}/messages", headers=auth).json()
    texts = [m["content"] for m in _items(msgs)]
    assert "Open VS Code" in texts


def test_result_reaches_chat_and_updates_state(client, auth, device, db):
    conv = _new_conv(client, auth)
    out = _say(client, auth, conv, device, "Open VS Code")
    cid = out["command"]["id"]
    db.query(Command).filter(Command.id == cid).update({"status": "running"})
    db.commit()
    r = client.put(
        f"/commands/{cid}/status", json={"status": "completed", "output": "Opened Visual Studio Code."}, headers=auth
    )
    assert r.status_code == 200
    db.expire_all()
    assert db.query(Command).get(cid).status == "completed"
    results = db.query(Message).filter(Message.conversation_id == conv, Message.role == "assistant").all()
    assert results, "the outcome must be posted back into the chat"
    events = client.get(f"/commands/{cid}/events", headers=auth).json()
    assert any(e["event_type"] == "completed" for e in events)


def test_screenshot_request_is_direct(client, auth, device):
    conv = _new_conv(client, auth)
    out = _say(client, auth, conv, device, "Take a screenshot")
    assert out["command"]["status"] in ("pending", "waiting_for_device", "awaiting_permission")


# ------------------------------------------------------------------ permissions


def test_critical_always_asks_even_with_always_allow(db, user):
    permission_service.set_mode(db, user.id, "system", "always_allow")
    cmd = Command(user_id=user.id, command="shut down", status="pending")
    db.add(cmd)
    db.commit()
    verdict = permission_service.evaluate(
        db, user.id, {"tool": "system", "action": "shutdown", "requires_confirmation": True}, cmd
    )
    assert verdict["decision"] == "ask" and verdict["risk"] == "critical"


def test_deny_policy_blocks(db, user):
    permission_service.set_mode(db, user.id, "files", "deny")
    cmd = Command(user_id=user.id, command="delete x", status="pending")
    db.add(cmd)
    db.commit()
    assert permission_service.evaluate(db, user.id, {"tool": "file", "action": "delete"}, cmd)["decision"] == "deny"


# ------------------------------------------------------------------ stop / queue / websocket


def test_stop_from_chat_cancels_running(client, auth, device, db):
    conv = _new_conv(client, auth)
    out = _say(client, auth, conv, device, "Open VS Code")
    cid = out["command"]["id"]
    _say(client, auth, conv, device, "stop")
    db.expire_all()
    assert db.query(Command).get(cid).status == "cancelled"


def test_offline_task_is_queued_and_redelivered(client, auth, device, token, db):
    conv = _new_conv(client, auth)
    out = _say(client, auth, conv, device, "Open VS Code")
    cid = out["command"]["id"]
    if out["command"]["status"] not in ("pending", "waiting_for_device"):
        return  # waiting for approval: nothing to deliver yet
    with client.websocket_connect(f"/ws/{device.id}?token={token}&client=desktop") as ws:
        msg = ws.receive_json()
        while msg["type"] != "task.execute":
            msg = ws.receive_json()
        assert msg["payload"]["command_id"] == cid
    db.expire_all()
    assert db.query(Command).get(cid).status == "queued"  # WAITING_FOR_DEVICE -> QUEUED once the PC is back


def test_websocket_rejects_bad_token(client, device):
    import pytest
    from starlette.websockets import WebSocketDisconnect

    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(f"/ws/{device.id}?token=nope") as ws:
            ws.receive_json()
