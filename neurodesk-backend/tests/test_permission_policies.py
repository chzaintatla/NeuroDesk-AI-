"""Permission routing, phase 6: how long a question and an approval stay valid by risk, the notification
preference, no duplicate prompts or endless re-reviews, and the Windows-elevation step staying separate."""
import json
from datetime import datetime, timedelta

from app.database.models import Command, Notification, PermissionRequest
from app.security import permission_service as ps
from app.services import approval_validator as av, execution_guard, permission_routing as pr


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


def _say(client, auth, conv, device, text="Take a screenshot", platform="mobile"):
    r = client.post(f"/conversations/{conv}/messages", json={"content": text, "device_id": device.id},
                    headers={**auth, "X-ND-Platform": platform, "X-ND-Surface": "chat"})
    assert r.status_code == 200, r.text
    return r.json()["command"]["id"]


def _conv(client, auth):
    return client.post("/conversations", json={}, headers=auth).json()["id"]


def _ask(client, auth, device, db, **kw):
    conv = _conv(client, auth)
    cid = _say(client, auth, conv, device, **kw)
    db.expire_all()
    return cid, conv, db.query(PermissionRequest).filter(PermissionRequest.command_id == cid).one()


def _fresh(db, model, pk):
    db.expire_all()
    return db.query(model).get(pk)


# ------------------------------------------------------------------ expiry by risk

def test_riskier_questions_expire_sooner():
    order = [ps.expiry_for(r) for r in ("safe", "sensitive", "dangerous", "critical")]
    assert order == sorted(order, reverse=True) and len(set(order)) == 4
    assert ps.expiry_for("critical") == timedelta(minutes=5)
    assert ps.expiry_for("something-new") == ps.REQUEST_TTL            # an unknown level gets the default
    assert ps.approval_valid_for("critical") < ps.approval_valid_for("sensitive") <= timedelta(minutes=10)


def test_a_request_gets_the_expiry_of_its_risk(db, user):
    for plan, risk in (({"tool": "file", "action": "read"}, "safe"), ({"tool": "file", "action": "delete"}, "dangerous"),
                       ({"tool": "system", "action": "shutdown"}, "critical")):
        cmd = Command(user_id=user.id, command="x", status="pending", execution_plan="{}")
        db.add(cmd)
        db.commit()
        ps.set_mode(db, user.id, "files", "ask_every_time")
        ps.set_mode(db, user.id, "system", "ask_every_time")
        verdict = ps.evaluate(db, user.id, plan, cmd)
        req = verdict["request"]
        assert verdict["risk"] == risk
        left = req.expires_at - datetime.utcnow()
        assert ps.expiry_for(risk) - timedelta(seconds=5) <= left <= ps.expiry_for(risk), (risk, left)


# ------------------------------------------------------------------ an approval is not good for ever

def test_an_old_approval_is_not_used_late(client, auth, device, db):
    cid, _, req = _ask(client, auth, device, db)
    assert client.post(f"/permissions/{req.id}/approve", headers=auth).status_code == 200
    db.expire_all()
    cmd, req = db.query(Command).get(cid), db.query(PermissionRequest).get(req.id)
    plan = json.loads(cmd.execution_plan)
    assert execution_guard.check(db, cmd, plan) is None                      # just approved: fine
    req.resolved_at = datetime.utcnow() - ps.approval_valid_for(req.risk_level) - timedelta(seconds=30)
    db.commit()
    assert execution_guard.check(db, cmd, plan) == "APPROVAL_EXPIRED"       # the PC was away too long


def test_a_critical_approval_goes_stale_sooner_than_an_ordinary_one(client, auth, device, db):
    cid, _, req = _ask(client, auth, device, db)
    client.post(f"/permissions/{req.id}/approve", headers=auth)
    db.expire_all()
    cmd, req = db.query(Command).get(cid), db.query(PermissionRequest).get(req.id)
    plan = json.loads(cmd.execution_plan)
    req.resolved_at = datetime.utcnow() - timedelta(minutes=7)               # between the two windows
    req.risk_level = "sensitive"
    db.commit()
    assert execution_guard.check(db, cmd, plan) is None
    req.risk_level = "critical"
    db.commit()
    assert execution_guard.check(db, cmd, plan) == "APPROVAL_EXPIRED"


def test_a_queued_task_whose_approval_went_stale_is_failed_not_run(client, auth, token, device, db):
    cid, _, req = _ask(client, auth, device, db)
    client.post(f"/permissions/{req.id}/approve", headers=auth)              # the PC is offline: it waits
    req = _fresh(db, PermissionRequest, req.id)
    req.resolved_at = datetime.utcnow() - timedelta(minutes=9)
    req.risk_level = "critical"
    db.commit()
    cmd = db.query(Command).get(cid)
    cmd.status = "pending"
    db.commit()
    with _ws(client, device, token, "desktop") as desk:
        got = _drain(desk)
    assert _of(got, "task.execute") == []                                     # it did not run
    assert _fresh(db, Command, cid).status == "failed"


# ------------------------------------------------------------------ notifications are the user's choice

def _permission_notifications(db, user):
    db.expire_all()
    return db.query(Notification).filter(Notification.user_id == user.id, Notification.kind == "permission").count()


def test_approval_notifications_are_on_by_default(client, auth, device, db, user):
    _ask(client, auth, device, db)
    assert _permission_notifications(db, user) == 1


def test_turning_notifications_off_keeps_the_request_visible(client, auth, device, db, user):
    assert client.put("/preferences", json={"key": "permission_notifications", "value": "off"}, headers=auth).status_code == 200
    cid, _, req = _ask(client, auth, device, db)
    assert _permission_notifications(db, user) == 0                           # no notification was made...
    pending = client.get("/permissions/pending", headers=auth).json()
    assert [p["request_id"] for p in pending] == [req.id]                     # ...but the question is still there to answer
    assert _fresh(db, Command, cid).status == "awaiting_permission"           # and nothing was approved for it
    client.put("/preferences", json={"key": "permission_notifications", "value": "on"}, headers=auth)
    _ask(client, auth, device, db)
    assert _permission_notifications(db, user) == 1


def test_notification_preferences_validate(client, auth):
    for key in ("permission_notifications", "permission_notify_other_devices"):
        assert client.put("/preferences", json={"key": key, "value": "maybe"}, headers=auth).status_code == 400
        assert client.put("/preferences", json={"key": key, "value": "on"}, headers=auth).status_code == 200


def test_the_notification_does_not_carry_secrets(client, auth, device, db, user):
    conv = _conv(client, auth)
    _say(client, auth, conv, device, text="Take a screenshot and use password hunter2")
    db.expire_all()
    rows = db.query(Notification).filter(Notification.user_id == user.id, Notification.kind == "permission").all()
    assert rows and not any("hunter2" in (r.message or "") for r in rows)


# ------------------------------------------------------------------ no duplicate prompts, no endless re-reviews

def test_the_same_question_twice_is_asked_once(client, auth, token, device, db):
    conv = _conv(client, auth)
    first = _say(client, auth, conv, device)
    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        second = _say(client, auth, conv, device)                              # repeated while the first is still open
        got = _drain(phone)
    db.expire_all()
    open_requests = db.query(PermissionRequest).filter(PermissionRequest.status == "pending", PermissionRequest.conversation_id == conv).all()
    assert [r.command_id for r in open_requests] == [first]                  # one question
    assert db.query(Command).get(second).status == "cancelled"                # the repeat never runs
    reminders = [m for m in _of(got, "permission.request") if m["payload"].get("reminder")]
    assert len(reminders) == 1 and reminders[0]["payload"]["request_id"] == open_requests[0].id   # the open one is shown again
    texts = [m["content"] for m in client.get(f"/conversations/{conv}/messages", headers=auth).json()["messages"]]
    assert any("did not ask twice" in t for t in texts)
    # answering it still works, once
    assert client.post(f"/permissions/{open_requests[0].id}/approve", headers=auth).status_code == 200


def test_different_conversations_or_apps_are_not_duplicates(client, auth, device, db):
    _, _, a = _ask(client, auth, device, db, platform="mobile")
    _, _, b = _ask(client, auth, device, db, platform="mobile")                # another conversation
    conv = _conv(client, auth)
    _say(client, auth, conv, device, platform="mobile")
    _say(client, auth, conv, device, platform="desktop")                       # same conversation, other app
    db.expire_all()
    assert db.query(PermissionRequest).filter(PermissionRequest.status == "pending", PermissionRequest.user_id == a.user_id).count() == 4


def test_a_task_that_keeps_changing_is_cancelled_not_asked_forever(client, auth, device, db):
    cid, _, req = _ask(client, auth, device, db)
    seen = [req.id]
    for n in range(av.MAX_VERSIONS - 1):                                       # each change after a review reissues it
        cmd = db.query(Command).get(cid)
        cmd.execution_plan = json.dumps({**json.loads(cmd.execution_plan), "powershell_command": f"echo change {n}"})
        db.commit()
        r = client.post(f"/permissions/{seen[-1]}/approve", headers=auth)
        assert r.status_code == 409 and r.json()["code"] == "ACTION_CHANGED"
        seen.append(r.json()["new_request_id"])
        db.expire_all()
    cmd = db.query(Command).get(cid)
    cmd.execution_plan = json.dumps({**json.loads(cmd.execution_plan), "powershell_command": "echo one more"})
    db.commit()
    r = client.post(f"/permissions/{seen[-1]}/approve", headers=auth)
    assert r.status_code == 409 and r.json()["code"] == "TOO_MANY_CHANGES"
    db.expire_all()
    assert db.query(Command).get(cid).status == "cancelled"
    assert db.query(PermissionRequest).filter(PermissionRequest.command_id == cid, PermissionRequest.status == "pending").count() == 0


# ------------------------------------------------------------------ Windows elevation stays separate

def _make_elevated(db, req):
    req.execution_requirement = "os_elevation"
    db.commit()


def test_approving_an_elevated_task_says_windows_still_has_to_ask(client, auth, token, device, db):
    cid, conv, req = _ask(client, auth, device, db)
    _make_elevated(db, req)
    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        assert client.post(f"/permissions/{req.id}/approve", headers=auth).status_code == 200
        got = _drain(phone)
    progress = [m["payload"]["progress"] for m in _of(got, "task.progress")]
    assert any("administrator prompt (UAC)" in p and "does not give administrator rights" in p for p in progress), progress
    texts = [m["content"] for m in client.get(f"/conversations/{conv}/messages", headers=auth).json()["messages"]]
    note = [t for t in texts if "administrator prompt" in t]
    assert note and "nothing runs with them until it is accepted" in note[0]
    assert not any("now running as administrator" in t.lower() or "has administrator" in t.lower() for t in texts)  # never claimed


def test_an_ordinary_approval_adds_no_windows_notice(client, auth, token, device, db):
    _, conv, req = _ask(client, auth, device, db)
    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        client.post(f"/permissions/{req.id}/approve", headers=auth)
        assert not [m for m in _of(_drain(phone), "task.progress") if "UAC" in str(m["payload"])]


def test_routing_an_elevated_request_to_the_phone_is_not_elevation():
    origin = {"platform": "mobile", "surface": "chat", "route": None, "conversation_id": 3}
    route = pr.resolve_route(origin, {"tool": "terminal", "op": "elevated"}, "critical")
    assert route["ui_route"].startswith("mobile:") and route["execution_requirement"] == "os_elevation"


def test_always_allow_never_makes_a_critical_task_skip_the_question(db, user):
    ps.set_mode(db, user.id, "system", "always_allow")                        # the user chose "always" earlier
    plan = {"tool": "system", "action": "shutdown", "requires_confirmation": True}
    decision, _, risk, _ = ps.policy_decision(db, user.id, plan)
    assert risk == "critical" and decision == "ask"
