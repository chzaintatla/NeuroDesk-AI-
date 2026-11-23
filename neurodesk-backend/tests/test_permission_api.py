"""Permission routing, phase 4: the API and live events around a request, and recovery.

PostgreSQL (here SQLite) is the source of truth: events only keep screens in step, and an app that missed them
-- or restarted -- gets the same answer from GET /permissions/pending or when it reconnects."""

import json
from datetime import datetime, timedelta

from app.core.security import create_access_token, hash_password
from app.database.models import Command, Device, PermissionRequest, User
from app.security import permission_service
from app.services import permission_routing as pr, selection_service
from app.websocket.manager import manager


def _ws(client, device, token, kind):
    return client.websocket_connect(f"/ws/{device.id}?token={token}&client={kind}")


def _drain(ws):
    ws.send_json({"type": "heartbeat", "payload": {}})
    seen = []
    while True:
        msg = ws.receive_json()
        if msg["type"] == "heartbeat":
            return seen
        seen.append(msg)


def _of(msgs, type_):
    return [m for m in msgs if m["type"] == type_]


def _ask(client, auth, device, db, platform="mobile", surface="chat", text="Take a screenshot"):
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    r = client.post(
        f"/conversations/{conv}/messages",
        json={"content": text, "device_id": device.id},
        headers={**auth, "X-ND-Platform": platform, "X-ND-Surface": surface},
    )
    cid = r.json()["command"]["id"]
    db.expire_all()
    return cid, conv, db.query(PermissionRequest).filter(PermissionRequest.command_id == cid).one()


def _fresh(db, model, pk):
    db.expire_all()
    return db.query(model).get(pk)


def _other_user_headers(db, email="api_other@example.com"):
    other = User(name="o", email=email, password=hash_password("x"), is_verified=1)
    db.add(other)
    db.commit()
    return {"Authorization": f"Bearer {create_access_token({'sub': other.email})}"}


# ------------------------------------------------------------------ GET /permissions/pending


def test_pending_lists_open_requests_from_the_database(client, auth, device, db):
    cid, conv, req = _ask(client, auth, device, db)
    items = client.get("/permissions/pending", headers=auth).json()
    assert [i["request_id"] for i in items] == [req.id]
    item = items[0]
    assert item["task_id"] == cid and item["conversation_id"] == conv and item["execution_device_id"] == device.id
    assert (
        item["ui_route"] == f"mobile:chat:conversation/{conv}"
        and item["fallback_ui_route"] == "mobile:pending_approvals"
    )
    assert item["summary"] and "execution_plan" not in item and "powershell_command" not in json.dumps(item)


def test_pending_filters_by_app_device_and_conversation(client, auth, device, db):
    _, conv_m, req_m = _ask(client, auth, device, db, platform="mobile")
    _, conv_d, req_d = _ask(client, auth, device, db, platform="desktop")
    ids = lambda r: sorted(i["request_id"] for i in r.json())
    assert ids(client.get("/permissions/pending", headers=auth)) == sorted([req_m.id, req_d.id])
    assert ids(client.get("/permissions/pending?platform=mobile", headers=auth)) == [req_m.id]
    assert ids(client.get("/permissions/pending", headers={**auth, "X-ND-Platform": "desktop"})) == [req_d.id]
    assert ids(client.get(f"/permissions/pending?conversation_id={conv_d}", headers=auth)) == [req_d.id]
    assert ids(client.get(f"/permissions/pending?device_id={device.id}", headers=auth)) == sorted([req_m.id, req_d.id])


def test_pending_hides_answered_expired_and_other_peoples(client, auth, device, db):
    _, _, answered = _ask(client, auth, device, db)
    _, _, expired = _ask(client, auth, device, db)
    _, _, live = _ask(client, auth, device, db)
    client.post(f"/permissions/{answered.id}/reject", headers=auth)
    expired.expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.commit()
    assert [i["request_id"] for i in client.get("/permissions/pending", headers=auth).json()] == [live.id]
    stranger = _other_user_headers(db)
    assert client.get("/permissions/pending", headers=stranger).json() == []
    assert (
        client.get(f"/permissions/pending?device_id={device.id}", headers=stranger).status_code == 404
    )  # not their PC


def test_special_paths_are_not_captured_by_the_id_route(client, auth):
    assert client.get("/permissions/settings", headers=auth).status_code == 200
    assert client.get("/permissions/audit-log", headers=auth).status_code == 200
    assert client.get("/permissions/pending", headers=auth).status_code == 200


# ------------------------------------------------------------------ GET /permissions/{id}


def test_get_one_request_with_its_trail(client, auth, device, db):
    _, _, req = _ask(client, auth, device, db)
    client.post(f"/permissions/{req.id}/approve", headers=auth)
    out = client.get(f"/permissions/{req.id}", headers=auth).json()
    assert out["status"] == "allowed_once" and out["decision"]["decision"] == "allow_once"
    assert [e["event"] for e in out["trail"]][0] == "created" and "approved" in [e["event"] for e in out["trail"]]
    assert "execution_plan" not in out


def test_other_users_request_is_not_readable_or_answerable_here(client, auth, device, db):
    _, _, req = _ask(client, auth, device, db)
    stranger = _other_user_headers(db, "api_other2@example.com")
    for method, path in (
        ("get", f"/permissions/{req.id}"),
        ("post", f"/permissions/{req.id}/approve"),
        ("post", f"/permissions/{req.id}/reject"),
        ("post", f"/permissions/{req.id}/acknowledge"),
        ("post", f"/permissions/{req.id}/cancel"),
    ):
        assert getattr(client, method)(path, headers=stranger).status_code == 404, path
    assert _fresh(db, PermissionRequest, req.id).status == "pending"


def test_expired_request_reads_as_expired(client, auth, device, db):
    _, _, req = _ask(client, auth, device, db)
    req.expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.commit()
    assert client.get(f"/permissions/{req.id}", headers=auth).json()["status"] == "expired"


# ------------------------------------------------------------------ approve / reject


def test_approve_modes_and_reject(client, auth, device, db, user):
    _, _, once = _ask(client, auth, device, db)
    r = client.post(f"/permissions/{once.id}/approve", headers=auth)
    assert (
        r.status_code == 200
        and r.json()["status"] == "allowed_once"
        and r.json()["request"]["status"] == "allowed_once"
    )

    _, _, sess = _ask(client, auth, device, db)
    assert (
        client.post(f"/permissions/{sess.id}/approve", json={"mode": "session"}, headers=auth).json()["status"]
        == "allowed_session"
    )
    assert permission_service.get_mode(db, user.id, sess.category) == "always_allow"  # for this session

    _, _, rej = _ask(client, auth, device, db)
    r = client.post(f"/permissions/{rej.id}/reject", headers=auth)
    assert r.json()["status"] == "denied" and r.json()["request"]["status"] == "denied"

    _, _, bad = _ask(client, auth, device, db)
    assert client.post(f"/permissions/{bad.id}/approve", json={"mode": "forever"}, headers=auth).status_code == 400
    assert _fresh(db, PermissionRequest, bad.id).status == "pending"


def test_approve_twice_is_idempotent_and_reject_after_approve_is_refused(client, auth, device, db):
    _, _, req = _ask(client, auth, device, db)
    assert client.post(f"/permissions/{req.id}/approve", headers=auth).status_code == 200
    again = client.post(f"/permissions/{req.id}/approve", headers=auth)
    assert again.status_code == 200 and again.json()["repeated"] is True
    assert client.post(f"/permissions/{req.id}/reject", headers=auth).status_code == 409


def test_old_respond_endpoint_still_works(client, auth, device, db):
    _, _, req = _ask(client, auth, device, db)
    r = client.post(f"/permissions/requests/{req.id}/respond", json={"decision": "allow_once"}, headers=auth)
    assert r.status_code == 200 and r.json()["status"] == "allowed_once"


# ------------------------------------------------------------------ live events


def test_answering_on_one_app_tells_the_other_with_ids_only(client, auth, token, device, db):
    cid, conv, req = _ask(client, auth, device, db)  # started on the phone
    with _ws(client, device, token, "desktop") as desk, _ws(client, device, token, "mobile") as phone:
        _drain(desk), _drain(phone)
        assert (
            client.post(f"/permissions/{req.id}/approve", headers={**auth, "X-ND-Platform": "desktop"}).status_code
            == 200
        )
        got_phone, got_desk = _drain(phone), _drain(desk)
    for got in (got_phone, got_desk):  # the phone can drop its card; the PC knows it was answered
        ev = _of(got, "permission.approved")
        assert len(ev) == 1
        p = ev[0]["payload"]
        assert (p["request_id"], p["task_id"], p["conversation_id"], p["target_device_id"]) == (
            req.id,
            cid,
            conv,
            device.id,
        )
        assert ev[0]["timestamp"] and ev[0]["event"] == "permission.approved"
        assert p["status"] == "allowed_once"
        # an event never carries what the task does
        assert not ({"execution_plan", "command_text", "summary", "details", "powershell_command"} & set(p))


def test_reject_and_cancel_and_invalidate_and_expiry_are_announced(client, auth, token, device, db):
    from app.services import sweeper
    import asyncio

    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        _, _, a = _ask(client, auth, device, db)
        client.post(f"/permissions/{a.id}/reject", headers=auth)
        _, _, b = _ask(client, auth, device, db)
        client.post(f"/permissions/{b.id}/cancel", headers=auth)
        _, _, c = _ask(client, auth, device, db)
        c.expires_at = datetime.utcnow() - timedelta(seconds=1)
        db.commit()
        asyncio.run(sweeper.expire_requests(db, datetime.utcnow()))
        got = _drain(phone)
    assert [m["payload"]["request_id"] for m in _of(got, "permission.rejected")] == [a.id]
    assert [m["payload"]["request_id"] for m in _of(got, "permission.cancelled")] == [b.id]
    assert [m["payload"]["request_id"] for m in _of(got, "permission.expired")] == [c.id]


def test_changed_action_is_announced_as_invalidated(client, auth, token, device, db):
    cid, _, req = _ask(client, auth, device, db)
    cmd = db.query(Command).get(cid)
    cmd.execution_plan = json.dumps({**json.loads(cmd.execution_plan), "powershell_command": "Remove-Item C:\\x"})
    db.commit()
    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        r = client.post(f"/permissions/{req.id}/approve", headers=auth)
        got = _drain(phone)
    assert r.status_code == 409 and r.json()["code"] == "ACTION_CHANGED"
    inv = _of(got, "permission.invalidated")
    assert [m["payload"]["request_id"] for m in inv] == [req.id]
    new_requests = _of(got, "permission.request")
    assert [m["payload"]["request_id"] for m in new_requests] == [r.json()["new_request_id"]]
    assert "execution_plan" not in new_requests[0]["payload"]


def test_delivery_is_announced_and_a_request_never_carries_the_task_script(client, auth, token, device, db):
    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        _, _, req = _ask(client, auth, device, db)
        got = _drain(phone)
    sent = _of(got, "permission.request")[0]["payload"]
    assert {
        "request_id",
        "command_id",
        "command_text",
        "category",
        "risk_level",
        "ui_route",
        "execution_requirement",
    } <= set(sent)
    assert "execution_plan" not in sent and "Remove-Item" not in json.dumps(sent)
    assert [m["payload"]["request_id"] for m in _of(got, "permission.delivered")] == [req.id]


# ------------------------------------------------------------------ acknowledge


def test_acknowledge_tracks_delivery_and_never_approves(client, auth, token, device, db):
    _, _, req = _ask(client, auth, device, db)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = client.post(
            f"/permissions/{req.id}/acknowledge",
            json={"status": "displayed"},
            headers={**auth, "X-ND-Device": str(device.id)},
        )
        got = _drain(desk)
    assert r.status_code == 200 and r.json() == {
        "request_id": req.id,
        "status": "pending",
        "routing_status": "displayed",
    }
    assert [m["payload"]["request_id"] for m in _of(got, "permission.displayed")] == [req.id]
    assert _fresh(db, Command, req.command_id).status == "awaiting_permission"  # still blocked
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        client.post(f"/permissions/{req.id}/acknowledge", json={"status": "displayed"}, headers=auth)
        assert _of(_drain(desk), "permission.displayed") == []  # said once, announced once
    assert (
        client.post(f"/permissions/{req.id}/acknowledge", json={"status": "approved"}, headers=auth).status_code == 400
    )
    assert client.post(f"/permissions/{req.id}/acknowledge", headers=auth).status_code == 200  # default: displayed


def test_acknowledge_after_an_answer_changes_nothing(client, auth, device, db):
    _, _, req = _ask(client, auth, device, db)
    client.post(f"/permissions/{req.id}/reject", headers=auth)
    before = _fresh(db, PermissionRequest, req.id).routing_status
    r = client.post(f"/permissions/{req.id}/acknowledge", json={"status": "displayed"}, headers=auth)
    assert r.json()["status"] == "denied" and r.json()["routing_status"] == before


# ------------------------------------------------------------------ cancel


def test_cancel_closes_the_request_and_the_task_it_holds(client, auth, token, device, db):
    cid, _, req = _ask(client, auth, device, db)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = client.post(f"/permissions/{req.id}/cancel", headers=auth)
        assert r.status_code == 200 and r.json()["status"] == "cancelled"
        assert _of(_drain(desk), "task.execute") == []
    assert _fresh(db, Command, cid).status == "cancelled"
    assert client.post(f"/permissions/{req.id}/cancel", headers=auth).status_code == 200  # repeat: fine
    late = client.post(f"/permissions/{req.id}/approve", headers=auth)
    assert late.status_code == 409 and late.json()["code"] == "CANCELLED"


def test_an_answered_request_cannot_be_cancelled(client, auth, device, db):
    cid, _, req = _ask(client, auth, device, db)
    client.post(f"/permissions/{req.id}/approve", headers=auth)
    assert client.post(f"/permissions/{req.id}/cancel", headers=auth).status_code == 409
    assert _fresh(db, PermissionRequest, req.id).status == "allowed_once"


# ------------------------------------------------------------------ recovery after a reconnect or restart


def test_app_that_reconnects_is_shown_its_open_requests(client, auth, token, device, db):
    _, conv, req = _ask(client, auth, device, db)  # the phone was not connected: kept pending
    assert req.routing_status == "pending_center"
    with _ws(client, device, token, "mobile") as phone:
        got = _drain(phone)
    again = _of(got, "permission.request")
    assert [m["payload"]["request_id"] for m in again] == [req.id]
    p = again[0]["payload"]
    assert p["resent"] is True and p["command_text"] and p["conversation_id"] == conv
    assert "execution_plan" not in p
    with _ws(client, device, token, "mobile") as phone:  # restarted again: still open, so shown again
        assert [m["payload"]["request_id"] for m in _of(_drain(phone), "permission.request")] == [req.id]


def test_reconnect_does_not_show_other_apps_or_closed_requests(client, auth, token, device, db):
    _, _, mobile_req = _ask(client, auth, device, db, platform="mobile")
    _, _, done = _ask(client, auth, device, db, platform="desktop")
    client.post(f"/permissions/{done.id}/reject", headers=auth)
    _, _, old = _ask(client, auth, device, db, platform="desktop")
    old.expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.commit()
    with _ws(client, device, token, "desktop") as desk:
        assert _of(_drain(desk), "permission.request") == []  # the phone's question stays with the phone
    selection_service.set_pref(db, mobile_req.user_id, pr.PREF_NOTIFY_OTHER, "on")
    with _ws(client, device, token, "desktop") as desk:
        assert [m["payload"]["request_id"] for m in _of(_drain(desk), "permission.request")] == [mobile_req.id]


class _DeadSocket:
    async def send_text(self, _):
        raise RuntimeError("connection lost")

    async def close(self, code=1000):
        pass


def test_delivery_failure_keeps_the_request_and_it_recovers(client, auth, token, device, db):
    dead = _DeadSocket()
    manager.active_connections.setdefault(device.id, []).append(dead)
    manager.kinds[dead] = "mobile"
    try:
        cid, _, req = _ask(client, auth, device, db)
    finally:
        manager.disconnect(dead, device.id)
    req = _fresh(db, PermissionRequest, req.id)
    assert req.routing_status == "pending_center" and req.status == "pending"  # not lost, not approved
    assert _fresh(db, Command, cid).status == "awaiting_permission"
    assert [i["request_id"] for i in client.get("/permissions/pending?platform=mobile", headers=auth).json()] == [
        req.id
    ]
    with _ws(client, device, token, "mobile") as phone:  # the database brings it back
        assert [m["payload"]["request_id"] for m in _of(_drain(phone), "permission.request")] == [req.id]


def test_request_for_one_pc_is_never_sent_to_another_pc(client, auth, token, device, db, user):
    second = Device(user_id=user.id, device_name="LAPTOP-TEST", os="Windows 11", status="online")
    db.add(second)
    db.commit()
    with _ws(client, second, token, "mobile") as other_pc_phone, _ws(client, device, token, "mobile") as phone:
        _drain(other_pc_phone), _drain(phone)
        _, _, req = _ask(client, auth, device, db)
        assert [m["payload"]["request_id"] for m in _of(_drain(phone), "permission.request")] == [req.id]
        assert _of(_drain(other_pc_phone), "permission.request") == []
