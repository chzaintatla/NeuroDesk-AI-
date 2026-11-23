"""Permission routing, phase 2: an approval is shown where the task was started, never "whoever connected last".

Real desktop and phone sockets are connected to the same PC. Each test checks WHO got the request, what the
database says, and that nothing is ever approved just because no screen was available."""

import json
from datetime import datetime, timedelta

import pytest

from app.database.models import Command, PermissionAuditEvent, PermissionRequest
from app.security import permission_service
from app.services import permission_audit, permission_routing as pr, selection_service


def _ws(client, device, token, kind):
    return client.websocket_connect(f"/ws/{device.id}?token={token}&client={kind}")


def _drain(ws):
    """Everything waiting on this socket, read up to our own heartbeat's acknowledgement."""
    ws.send_json({"type": "heartbeat", "payload": {}})
    seen = []
    while True:
        msg = ws.receive_json()
        if msg["type"] == "heartbeat":
            return seen
        seen.append(msg)


def _of(msgs, type_):
    return [m for m in msgs if m["type"] == type_]


def _conv(client, auth):
    return client.post("/conversations", json={}, headers=auth).json()["id"]


def _say(client, auth, conv, device, text, **headers):
    r = client.post(
        f"/conversations/{conv}/messages", json={"content": text, "device_id": device.id}, headers={**auth, **headers}
    )
    assert r.status_code == 200, r.text
    return r.json()["command"]


def _request(db, command_id):
    db.expire_all()
    return db.query(PermissionRequest).filter(PermissionRequest.command_id == command_id).one()


def _hdr(platform, surface=None, route=None, device=None):
    h = {"X-ND-Platform": platform}
    if surface:
        h["X-ND-Surface"] = surface
    if route:
        h["X-ND-Route"] = route
    if device is not None:
        h["X-ND-Device"] = str(device)
    return h


# ------------------------------------------------------------------ chat on each app


def test_mobile_chat_approval_goes_to_the_phone_only(client, auth, token, device, db):
    conv = _conv(client, auth)
    with _ws(client, device, token, "desktop") as desk, _ws(client, device, token, "mobile") as phone:
        _drain(desk), _drain(phone)
        cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("mobile", "chat"))
        assert cmd["status"] == "awaiting_permission"
        got_phone, got_desk = _drain(phone), _drain(desk)
    assert len(_of(got_phone, "permission.request")) == 1
    assert _of(got_desk, "permission.request") == []  # not shown on the PC just because it is connected

    req = _request(db, cmd["id"])
    assert (req.initiating_platform, req.initiating_surface) == ("mobile", "chat")
    assert req.preferred_ui_route == f"mobile:chat:conversation/{conv}"
    assert req.fallback_ui_route == "mobile:pending_approvals"
    assert req.conversation_id == conv and req.task_id == cmd["id"] and req.execution_device_id == device.id
    assert req.routing_status == "delivered" and req.status == "pending"
    payload = _of(got_phone, "permission.request")[0]["payload"]
    assert payload["request_id"] == req.id and payload["ui_route"] == req.preferred_ui_route
    assert payload["conversation_id"] == conv and payload["summary"]


def test_desktop_chat_approval_goes_to_the_desktop_only(client, auth, token, device, db):
    conv = _conv(client, auth)
    with _ws(client, device, token, "desktop") as desk, _ws(client, device, token, "mobile") as phone:
        _drain(desk), _drain(phone)
        cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("desktop", "chat"))
        got_phone, got_desk = _drain(phone), _drain(desk)
    assert len(_of(got_desk, "permission.request")) == 1
    assert _of(got_phone, "permission.request") == []  # a mobile that happens to be connected is not asked
    assert _request(db, cmd["id"]).preferred_ui_route.startswith("desktop:chat")


def test_tool_screen_origin_is_kept(client, auth, token, device, db):
    with _ws(client, device, token, "desktop") as desk, _ws(client, device, token, "mobile") as phone:
        _drain(desk), _drain(phone)
        r = client.post(
            "/system/run-command",
            json={"device_id": device.id, "command": "git status"},
            headers={**auth, **_hdr("desktop", "terminal", "tools/terminal")},
        )
        assert r.status_code == 200 and r.json()["status"] == "awaiting_permission"
        got_desk, got_phone = _drain(desk), _drain(phone)
    assert len(_of(got_desk, "permission.request")) == 1 and _of(got_phone, "permission.request") == []
    req = _request(db, r.json()["command_id"])
    assert (req.initiating_surface, req.initiating_route) == ("terminal", "tools/terminal")
    assert req.preferred_ui_route == "desktop:terminal:tools/terminal"
    assert req.conversation_id is None


def test_old_app_without_origin_still_gets_the_request(client, auth, token, device, db):
    """No headers and no `source`: an older app. The request goes to whatever is connected, as it always did."""
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        r = client.post("/system/run-command", json={"device_id": device.id, "command": "git status"}, headers=auth)
        got = _drain(desk)
    assert len(_of(got, "permission.request")) == 1
    req = _request(db, r.json()["command_id"])
    assert req.initiating_platform is None and req.preferred_ui_route.startswith("any:")


# ------------------------------------------------------------------ the originating app is not connected


def test_phone_not_connected_keeps_the_request_pending_and_does_not_leak_it(client, auth, token, device, db):
    conv = _conv(client, auth)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("mobile", "chat"))
        got = _drain(desk)
    assert _of(got, "permission.request") == []  # the PC is not a substitute for the phone
    req = _request(db, cmd["id"])
    assert req.routing_status == "pending_center" and req.status == "pending"  # kept, never approved
    db.expire_all()
    assert db.query(Command).get(cmd["id"]).status == "awaiting_permission"  # and the task is still blocked
    pending = pr.get_pending_requests(db, req.user_id, platform="mobile")
    assert [p["request_id"] for p in pending] == [req.id]
    assert pr.get_pending_requests(db, req.user_id, platform="desktop") == []  # not in the PC's list either
    events = [e["event"] for e in permission_audit.trail(db, req.id)]
    assert events[0] == "created" and "fallback_pending_center" in events


def test_other_device_gets_it_only_if_the_user_allowed_that(client, auth, token, device, db, user):
    selection_service.set_pref(db, user.id, pr.PREF_NOTIFY_OTHER, "on")
    conv = _conv(client, auth)
    with _ws(client, device, token, "desktop") as desk:
        _drain(desk)
        cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("mobile", "chat"))
        got = _drain(desk)
    assert len(_of(got, "permission.request")) == 1
    note = _of(got, "permission.routing_fallback")
    assert note and note[0]["payload"]["original_ui_route"].startswith("mobile:chat")
    req = _request(db, cmd["id"])
    assert req.routing_status == "rerouted" and req.status == "pending"  # still needs the user's decision
    # it is listed for the app that now shows it
    assert [p["request_id"] for p in pr.get_pending_requests(db, user.id, platform="desktop")] == [req.id]


def test_reconnect_shows_the_pending_request(client, auth, token, device, db):
    conv = _conv(client, auth)
    cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("mobile", "chat"))
    req = _request(db, cmd["id"])
    assert req.routing_status == "pending_center"
    import asyncio

    with _ws(client, device, token, "mobile") as phone:
        _drain(phone)
        assert asyncio.run(pr.resolve_fallback(db, req.id)) == "delivered"
        got = _drain(phone)
    assert len(_of(got, "permission.request")) == 1
    db.expire_all()
    assert db.query(PermissionRequest).get(req.id).routing_status == "delivered"


# ------------------------------------------------------------------ the origin is routing context, not trust


def test_bad_origin_values_are_ignored(client, auth, token, device, db):
    conv = _conv(client, auth)
    cmd = _say(
        client,
        auth,
        conv,
        device,
        "Take a screenshot",
        **{
            "X-ND-Platform": "mobile",
            "X-ND-Surface": "evil_surface",
            "X-ND-Route": "bad route; drop table",
            "X-ND-Device": "999999",
        },
    )
    req = _request(db, cmd["id"])
    assert req.initiating_surface == "chat"  # unknown surface -> the default for a chat message
    assert req.initiating_route is None  # a route with odd characters is dropped
    assert req.initiating_device_id is None  # not one of this user's devices
    assert req.initiating_platform == "mobile"


def test_a_followup_keeps_the_origin_of_the_task_before_it(db, user, device):
    parent = Command(
        user_id=user.id,
        device_id=device.id,
        command="a",
        status="completed",
        conversation_id=None,
        execution_plan=json.dumps(
            {"origin": {"platform": "mobile", "surface": "file_manager", "route": "tools/files", "device_id": None}}
        ),
    )
    db.add(parent)
    db.commit()
    token = pr.bind_origin({"platform": "desktop", "surface": "terminal"})  # the user has since moved to another screen
    try:
        origin = pr.resolve_origin(
            db, user.id, source="desktop", conversation_id=None, plan={"chained_from": parent.id}
        )
    finally:
        pr.reset_origin(token)
    assert (origin["platform"], origin["surface"], origin["route"]) == ("mobile", "file_manager", "tools/files")


def test_device_header_must_be_owned_by_the_user(db, user, device):
    token = pr.bind_origin({"platform": "desktop", "device_id": device.id})
    try:
        assert pr.resolve_origin(db, user.id, source="", conversation_id=None, plan={})["device_id"] == device.id
        assert pr.resolve_origin(db, user.id + 1000, source="", conversation_id=None, plan={})["device_id"] is None
    finally:
        pr.reset_origin(token)


# ------------------------------------------------------------------ routing is not authorisation


def test_execution_requirement_is_separate_from_the_ui_route():
    origin = {"platform": "mobile", "surface": "terminal", "route": None, "conversation_id": 5}
    elevated = pr.resolve_route(origin, {"tool": "terminal", "op": "elevated"}, "dangerous")
    assert elevated["execution_requirement"] == "os_elevation"  # the UAC prompt still has to be answered at the PC
    assert elevated["ui_route"] == "mobile:terminal"
    assert pr.resolve_route(origin, {}, "critical")["execution_requirement"] == "explicit_confirmation"
    assert pr.resolve_route(origin, {}, "safe")["execution_requirement"] == "app_approval"
    assert (
        pr.resolve_route(origin, {"local_confirmation": True}, "safe")["execution_requirement"] == "local_confirmation"
    )


def test_delivery_report_never_approves(client, auth, token, device, db):
    conv = _conv(client, auth)
    cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("mobile", "chat"))
    req = _request(db, cmd["id"])
    pr.record_delivery_status(db, req.id, "displayed", device_id=device.id)
    db.expire_all()
    req = db.query(PermissionRequest).get(req.id)
    assert req.routing_status == "displayed" and req.status == "pending"
    pr.record_delivery_status(db, req.id, "delivered")  # cannot go backwards
    db.expire_all()
    assert db.query(PermissionRequest).get(req.id).routing_status == "displayed"
    with pytest.raises(ValueError):
        pr.record_delivery_status(db, req.id, "approved")  # a client cannot report a decision this way


def test_expired_requests_are_not_listed(db, user, device):
    cmd = Command(user_id=user.id, device_id=device.id, command="x", status="awaiting_permission", execution_plan="{}")
    db.add(cmd)
    db.commit()
    live = PermissionRequest(
        user_id=user.id,
        command_id=cmd.id,
        category="files",
        risk_level="safe",
        task_id=cmd.id,
        execution_device_id=device.id,
        initiating_platform="mobile",
        expires_at=datetime.utcnow() + timedelta(minutes=5),
    )
    old = PermissionRequest(
        user_id=user.id,
        command_id=cmd.id,
        category="files",
        risk_level="safe",
        task_id=cmd.id,
        execution_device_id=device.id,
        initiating_platform="mobile",
        expires_at=datetime.utcnow() - timedelta(minutes=1),
    )
    db.add_all([live, old])
    db.commit()
    assert [p["request_id"] for p in pr.get_pending_requests(db, user.id, device_id=device.id)] == [live.id]


# ------------------------------------------------------------------ nothing secret in what is stored or sent


def test_summary_and_details_hide_secrets():
    assert "hunter2" not in pr.summarize("log in with password hunter2 and pin 4321", {})
    assert (
        pr.details_of(
            {"tool": "browser", "action": "open", "target": "https://x.example/p?token=abc123&u=1"}, "browser"
        )["target"]
        == "https://x.example/p"
    )


def test_approval_request_audit_trail(client, auth, device, db):
    conv = _conv(client, auth)
    cmd = _say(client, auth, conv, device, "Take a screenshot", **_hdr("mobile", "chat"))
    req = _request(db, cmd["id"])
    rows = db.query(PermissionAuditEvent).filter_by(permission_request_id=req.id).all()
    assert {r.event_type for r in rows} >= {"created"}
    assert all(r.user_id == req.user_id and r.task_id == cmd["id"] for r in rows)
    assert not any("password" in (r.detail or "").lower() for r in rows)
