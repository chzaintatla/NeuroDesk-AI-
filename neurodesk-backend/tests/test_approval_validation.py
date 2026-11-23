"""Permission routing, phase 3: an answer only counts if the server says so.

Covers: one final decision (also under simultaneous approve/reject), repeats, other users, expiry and
cancellation, an action that changed after it was shown, and the last check before a task is sent -- including
the older /commands/{id}/confirm endpoint, which used to run a task without any approval."""

import json
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta

from app.core.security import create_access_token, hash_password
from app.database.models import Command, PermissionDecision, PermissionRequest, User
from app.security import permission_service
from app.services import approval_validator as av, execution_guard, permission_audit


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


def _sent(msgs):
    return [m for m in msgs if m["type"] == "task.execute"]


def _ask(client, auth, device, db):
    """A task that needs approval, started from the phone's chat. Returns (command_id, request)."""
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    r = client.post(
        f"/conversations/{conv}/messages",
        json={"content": "Take a screenshot", "device_id": device.id},
        headers={**auth, "X-ND-Platform": "mobile", "X-ND-Surface": "chat"},
    )
    cid = r.json()["command"]["id"]
    db.expire_all()
    return cid, db.query(PermissionRequest).filter(PermissionRequest.command_id == cid).one()


def _respond(client, auth, req_id, decision, **headers):
    return client.post(
        f"/permissions/requests/{req_id}/respond", json={"decision": decision}, headers={**auth, **headers}
    )


def _fresh(db, model, pk):
    db.expire_all()
    return db.query(model).get(pk)


def _decisions(db, req_id):
    db.expire_all()
    return db.query(PermissionDecision).filter_by(permission_request_id=req_id).count()


# ------------------------------------------------------------------ the normal case


def test_approval_is_recorded_bound_to_the_action_and_sent_once(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    assert req.approved_action_hash and req.task_version == 1
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = _respond(client, auth, req.id, "allow_once", **{"X-ND-Device": str(device.id)})
        assert r.status_code == 200 and r.json()["status"] == "allowed_once"
        sent = _sent(_drain(desk))
    assert len(sent) == 1 and sent[0]["payload"]["command_id"] == cid
    req = _fresh(db, PermissionRequest, req.id)
    row = db.query(PermissionDecision).filter_by(permission_request_id=req.id).one()
    assert (row.decision, row.user_id, row.device_id) == ("allow_once", req.user_id, device.id)
    assert row.approved_action_hash == req.approved_action_hash and row.task_version == 1
    assert req.responded_by_device_id == device.id and req.resolved_at is not None
    events = [e["event"] for e in permission_audit.trail(db, req.id)]
    assert "approved" in events


def test_a_deny_stops_the_task(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        assert _respond(client, auth, req.id, "deny").json()["status"] == "denied"
        assert _sent(_drain(desk)) == []
    assert _fresh(db, Command, cid).status == "denied"


def test_unknown_decision_is_refused(client, auth, device, db):
    _, req = _ask(client, auth, device, db)
    assert _respond(client, auth, req.id, "sure").status_code == 400
    assert _fresh(db, PermissionRequest, req.id).status == "pending"


# ------------------------------------------------------------------ one final decision


def test_duplicate_click_is_accepted_but_runs_once(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        first = _respond(client, auth, req.id, "allow_once")
        again = _respond(client, auth, req.id, "allow_once")
        sent = _sent(_drain(desk))
    assert first.status_code == 200 and "repeated" not in first.json()
    assert again.status_code == 200 and again.json()["repeated"] is True
    assert len(sent) == 1  # not sent twice
    assert _decisions(db, req.id) == 1


def test_conflicting_second_answer_is_refused(client, auth, device, db):
    _, req = _ask(client, auth, device, db)
    assert _respond(client, auth, req.id, "allow_once").status_code == 200
    late_deny = _respond(client, auth, req.id, "deny")
    assert late_deny.status_code == 409 and late_deny.json()["code"] == "ALREADY_RESOLVED"
    assert _fresh(db, PermissionRequest, req.id).status == "allowed_once"
    _, req2 = _ask(client, auth, device, db)
    assert _respond(client, auth, req2.id, "deny").status_code == 200
    assert _respond(client, auth, req2.id, "allow_once").status_code == 409
    assert _fresh(db, PermissionRequest, req2.id).status == "denied"


def test_simultaneous_approve_and_reject_have_one_winner(client, auth, token, device, db):
    for _ in range(4):
        cid, req = _ask(client, auth, device, db)
        with _ws(client, device, token, "desktop") as desk:
            _drain(desk)
            with ThreadPoolExecutor(2) as pool:
                a = pool.submit(_respond, client, auth, req.id, "allow_once")
                b = pool.submit(_respond, client, auth, req.id, "deny")
                codes = sorted([a.result().status_code, b.result().status_code])
            sent = _sent(_drain(desk))
        assert codes == [200, 409], codes
        assert _decisions(db, req.id) == 1
        req = _fresh(db, PermissionRequest, req.id)
        if req.status == "denied":
            assert _fresh(db, Command, cid).status == "denied" and sent == []
        else:
            assert req.status == "allowed_once" and len(sent) == 1  # approved and sent exactly once


# ------------------------------------------------------------------ whose request, which task


def test_another_users_request_cannot_be_answered(client, auth, device, db):
    _, req = _ask(client, auth, device, db)
    other = User(name="o", email="approver@example.com", password=hash_password("x"), is_verified=1)
    db.add(other)
    db.commit()
    h = {"Authorization": f"Bearer {create_access_token({'sub': other.email})}"}
    assert _respond(client, h, req.id, "allow_once").status_code == 404
    assert _fresh(db, PermissionRequest, req.id).status == "pending" and _decisions(db, req.id) == 0


def test_a_request_cannot_approve_a_different_task(client, auth, device, db, user):
    cid, req = _ask(client, auth, device, db)
    other = Command(
        user_id=user.id,
        device_id=device.id,
        command="something else",
        status="awaiting_permission",
        execution_plan="{}",
    )
    db.add(other)
    db.commit()
    req.task_id = other.id  # a request id reused against another task
    db.commit()
    r = _respond(client, auth, req.id, "allow_once")
    assert r.status_code == 409 and r.json()["code"] == "WRONG_TASK"
    assert (
        _fresh(db, Command, cid).status == "awaiting_permission"
        and _fresh(db, Command, other.id).status == "awaiting_permission"
    )


# ------------------------------------------------------------------ expired and cancelled


def test_expired_request_is_refused_and_never_runs(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    req.expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.commit()
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = _respond(client, auth, req.id, "allow_once")
        assert r.status_code == 410 and r.json()["code"] == "EXPIRED"
        assert _sent(_drain(desk)) == []
    assert _fresh(db, PermissionRequest, req.id).status == "expired"
    assert _fresh(db, Command, cid).status == "cancelled"
    assert _respond(client, auth, req.id, "allow_once").status_code == 410  # and it stays refused


def test_cancelling_the_task_closes_its_open_request(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    assert client.post(f"/commands/{cid}/cancel", headers=auth).status_code == 200
    assert _fresh(db, PermissionRequest, req.id).status == "cancelled"
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = _respond(client, auth, req.id, "allow_once")
        assert r.status_code == 409 and r.json()["code"] == "CANCELLED"
        assert _sent(_drain(desk)) == []
    assert _fresh(db, Command, cid).status == "cancelled"


def test_emergency_stop_closes_open_requests(client, auth, device, db):
    cid, req = _ask(client, auth, device, db)
    assert client.post(f"/devices/{device.id}/stop", headers=auth).status_code == 200
    assert _fresh(db, PermissionRequest, req.id).status == "cancelled"
    assert _respond(client, auth, req.id, "allow_once").status_code == 409


# ------------------------------------------------------------------ the action changed after it was shown


def _change_plan(db, cid, **changes):
    cmd = db.query(Command).get(cid)
    plan = json.loads(cmd.execution_plan)
    plan.update(changes)
    cmd.execution_plan = json.dumps(plan)
    db.commit()


def test_changed_action_invalidates_the_approval_and_asks_again(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    _change_plan(db, cid, powershell_command="Remove-Item C:\\important -Recurse")  # not what was shown
    with _ws(client, device, token, "desktop") as desk, _ws(client, device, token, "mobile") as phone:
        _drain(desk), _drain(phone)
        r = _respond(client, auth, req.id, "allow_once")
        got, got_phone = _drain(desk), _drain(phone)
    assert r.status_code == 409 and r.json()["code"] == "ACTION_CHANGED" and r.json()["new_request_id"]
    assert _sent(got) == [] and _sent(got_phone) == []  # the changed action was NOT run
    old = _fresh(db, PermissionRequest, req.id)
    new = _fresh(db, PermissionRequest, r.json()["new_request_id"])
    assert old.status == "invalidated" and new.status == "pending" and new.task_version == 2
    assert new.approved_action_hash != old.approved_action_hash
    # shown again for review where the task started (the phone's chat), not on the PC
    again = [m for m in got_phone if m["type"] == "permission.request"]
    assert [m["payload"]["request_id"] for m in again] == [new.id] and again[0]["payload"]["reissued"] is True
    assert not any(m["type"] == "permission.request" for m in got)
    assert _fresh(db, Command, cid).status == "awaiting_permission"
    # the old request stays dead; the new one is what can be approved
    assert _respond(client, auth, old.id, "allow_once").json()["code"] == "INVALIDATED"
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        assert _respond(client, auth, new.id, "allow_once").status_code == 200
        assert len(_sent(_drain(desk))) == 1
    events = [e["event"] for e in permission_audit.trail(db, old.id)]
    assert "invalidated" in events


def test_routing_details_are_not_part_of_what_was_approved(client, auth, device, db):
    cid, req = _ask(client, auth, device, db)
    _change_plan(db, cid, origin={"platform": "desktop", "surface": "terminal"}, next_index=3, calls=[{"tool": "x"}])
    assert _respond(client, auth, req.id, "allow_once").status_code == 200


def test_fingerprint_ignores_json_round_trips_and_follows_material_fields():
    plan = {
        "tool": "file",
        "action": "delete",
        "target": "F:\\a",
        "powershell_command": "x",
        "n": 1.5,
        "origin": {"p": 1},
    }
    assert av.action_fingerprint(plan) == av.action_fingerprint(json.loads(json.dumps(plan)))
    assert av.action_fingerprint(plan) == av.action_fingerprint({**plan, "origin": {"p": 2}, "calls": [1]})
    for field, value in (("target", "F:\\b"), ("powershell_command", "y"), ("action", "copy"), ("tool", "browser")):
        assert av.action_fingerprint({**plan, field: value}) != av.action_fingerprint(plan), field


# ------------------------------------------------------------------ the last check before anything is sent


def test_confirm_endpoint_no_longer_skips_approval(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = client.post(f"/commands/{cid}/confirm", headers=auth)
        assert r.status_code == 403
        assert _sent(_drain(desk)) == []
    assert _fresh(db, Command, cid).status == "awaiting_permission"  # left exactly as it was
    assert _fresh(db, PermissionRequest, req.id).status == "pending"


def test_confirm_cannot_revive_a_denied_task(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    _respond(client, auth, req.id, "deny")
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        assert client.post(f"/commands/{cid}/confirm", headers=auth).status_code == 403
        assert _sent(_drain(desk)) == []
    assert _fresh(db, Command, cid).status == "denied"


def test_reconnecting_pc_is_not_handed_an_unapproved_task(client, auth, token, device, db):
    cid, req = _ask(client, auth, device, db)
    cmd = db.query(Command).get(cid)
    cmd.status = "pending"  # as it briefly is between being created and being checked
    db.commit()
    with _ws(client, device, token, "desktop") as desk:
        assert _sent(_drain(desk)) == []
    assert _fresh(db, PermissionRequest, req.id).status == "pending"


def test_settings_that_change_to_deny_stop_an_approved_task(client, auth, token, device, db, user):
    cid, req = _ask(client, auth, device, db)
    permission_service.set_mode(db, user.id, req.category, "deny")  # changed after the question was shown
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = _respond(client, auth, req.id, "allow_once")
        assert r.status_code == 409 and r.json()["code"] == "POLICY_DENIED"
        assert _sent(_drain(desk)) == []
    assert _fresh(db, Command, cid).status == "cancelled"


def test_guard_blocks_a_plan_that_differs_from_the_approved_one(client, auth, device, db):
    cid, req = _ask(client, auth, device, db)
    assert _respond(client, auth, req.id, "allow_once").status_code == 200
    db.expire_all()  # the request was answered through the API, in another session
    cmd = db.query(Command).get(cid)
    plan = json.loads(cmd.execution_plan)
    assert execution_guard.check(db, cmd, plan) is None
    assert execution_guard.check(db, cmd, {**plan, "target": "somewhere else"}) == "ACTION_CHANGED"


def test_guard_allows_what_policy_allows_without_a_question(db, user, device):
    permission_service.set_mode(db, user.id, "applications", "always_allow")
    cmd = Command(user_id=user.id, device_id=device.id, command="open", status="pending", execution_plan="{}")
    db.add(cmd)
    db.commit()
    plan = {"tool": "application", "action": "open", "target": "Notepad"}
    assert execution_guard.check(db, cmd, plan) is None
    assert (
        execution_guard.check(db, cmd, {"tool": "system", "action": "shutdown", "requires_confirmation": True})
        == "NO_APPROVAL"
    )
