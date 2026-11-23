"""Phase 8: every route needs sign-in (except a short public list), one user can never reach another user's data,
secrets never reach the logs, and uploaded files are safe and expire."""

import io
import json
import logging
import os
import re
import time
import uuid

import pytest

from app.core.log_redaction import RedactingFilter, redact
from app.core.security import create_access_token, hash_password
from app.database.models import BrowserEmailSession, Command, Conversation, Device, Message, PermissionRequest, User
from app.main import app

PUBLIC = {
    "/",
    "/health",
    "/app/version",
    "/openapi.json",
    "/docs",
    "/docs/oauth2-redirect",
    "/redoc",
    "/gmail/oauth/callback",  # Google's redirect: checked by its signed state instead
}


def test_every_route_needs_sign_in(client):
    open_routes = []
    for route in app.routes:
        for method in sorted(getattr(route, "methods", None) or []):
            if method in ("HEAD", "OPTIONS") or route.path in PUBLIC:
                continue
            path = re.sub(r"\{[^}]+\}", "1", route.path)
            code = client.request(method, path, json={}).status_code
            if code not in (401, 403, 405, 422):
                open_routes.append(f"{method} {route.path} -> {code}")
    assert open_routes == []


@pytest.fixture()
def other(db):
    u = User(
        name="Other",
        email=f"o_{uuid.uuid4().hex[:8]}@example.com",
        password=hash_password("Password@123"),
        is_verified=1,
    )
    db.add(u)
    db.commit()
    db.refresh(u)
    return {"Authorization": f"Bearer {create_access_token({'sub': u.email})}"}


def test_other_user_cannot_reach_my_data(client, auth, other, db, user, device):
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    client.post(
        f"/conversations/{conv}/messages", json={"content": "open notepad", "device_id": device.id}, headers=auth
    )
    cmd = db.query(Command).filter(Command.user_id == user.id).order_by(Command.id.desc()).first()
    req = PermissionRequest(user_id=user.id, command_id=cmd.id, category="files", risk_level="high", status="pending")
    sess = BrowserEmailSession(
        user_id=user.id,
        device_id=device.id,
        install_id="i",
        browser="Chrome",
        profile_label="Work",
        account_index=0,
        status="available",
    )
    db.add_all([req, sess])
    db.commit()

    probes = [
        ("GET", f"/conversations/{conv}"),
        ("GET", f"/conversations/{conv}/messages"),
        ("PATCH", f"/conversations/{conv}"),
        ("DELETE", f"/conversations/{conv}"),
        ("POST", f"/conversations/{conv}/messages"),
        ("PUT", f"/conversations/{conv}/email-session"),
        ("GET", f"/commands/{cmd.id}"),
        ("GET", f"/commands/{cmd.id}/result"),
        ("GET", f"/commands/{cmd.id}/events"),
        ("POST", f"/commands/{cmd.id}/cancel"),
        ("PUT", f"/commands/{cmd.id}/status"),
        ("DELETE", f"/commands/{cmd.id}"),
        ("POST", f"/commands/{cmd.id}/progress"),
        ("POST", f"/commands/{cmd.id}/external-permission"),
        ("GET", f"/devices/{device.id}"),
        ("GET", f"/devices/{device.id}/state"),
        ("POST", f"/devices/{device.id}/stop"),
        ("DELETE", f"/devices/{device.id}"),
        ("GET", f"/permissions/requests/{req.id}"),
        ("POST", f"/permissions/requests/{req.id}/respond"),
    ]
    bodies = {
        "PATCH": {"title": "x"},
        "POST": {
            "content": "x",
            "device_id": device.id,
            "text": "x",
            "app": "a",
            "action": "b",
            "decision": "allow_once",
        },
        "PUT": {"status": "completed", "session_id": sess.id},
    }
    leaks = []
    for method, path in probes:
        r = client.request(method, path, json=bodies.get(method, {}), headers=other)
        if r.status_code < 400:
            leaks.append(f"{method} {path} -> {r.status_code}")
    assert leaks == []
    # and lists show nothing of mine
    listed = client.get("/conversations", headers=other).json()
    items = listed["items"] if isinstance(listed, dict) else listed
    assert conv not in [c["id"] for c in items]
    assert conv not in [c["id"] for c in client.get("/conversations/search?q=notepad", headers=other).json()]
    assert client.get("/email/browser-sessions", headers=other).json() == []
    assert req.id not in [p["id"] for p in client.get("/permissions/requests/pending", headers=other).json()]
    # nothing changed
    db.expire_all()
    assert (
        db.query(Conversation).get(conv).is_deleted == 0 and db.query(PermissionRequest).get(req.id).status == "pending"
    )


def test_policy_cannot_target_another_users_account(client, auth, other, db, user, device):
    sess = BrowserEmailSession(
        user_id=user.id,
        device_id=device.id,
        install_id="i2",
        browser="Chrome",
        profile_label="W",
        account_index=1,
        status="available",
    )
    db.add(sess)
    db.commit()
    r = client.put(
        "/email/policy", json={"session_id": sess.id, "mode": "auto", "allowed_recipients": "@x.com"}, headers=other
    )
    assert r.status_code == 404


def test_log_redaction():
    assert "secret.jwt" not in redact("WebSocket /ws/3?token=abc.secret.jwt&client=mobile [accepted]")
    assert redact("Authorization: Bearer eyJabc.def.ghi") == "Authorization: Bearer [redacted]"
    assert "hunter2" not in redact('{"email": "a@b.com", "password": "hunter2"}')
    assert "a@b.com" in redact('{"email": "a@b.com", "password": "hunter2"}')
    jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhQGIuY29tIn0.sigsigsigsig"
    assert "sigsigsigsig" not in redact(f"token was {jwt}")


def test_redaction_applies_to_uvicorn_access_lines(caplog):
    logger = logging.getLogger("uvicorn.error")
    logger.addFilter(RedactingFilter())
    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        logger.info(
            '%s - "WebSocket %s" [accepted]',
            "127.0.0.1:5000",
            "/ws/7?token=eyJhbGciOiJ.eyJzdWIiOiJ4In0.abcdefabcdef&client=mobile",
        )
    assert "abcdefabcdef" not in caplog.text and "[redacted]" in caplog.text


def test_upload_name_cannot_choose_the_path(client, auth):
    r = client.post(
        "/files/upload",
        files={"file": ("..\\..\\evil.png/..\\x.exe", io.BytesIO(b"hello"), "application/octet-stream")},
        headers=auth,
    )
    assert r.status_code == 200
    fid = r.json()["file_id"]
    from app.api.files import FILES_DIR
    from app.database.db import SessionLocal
    from app.database.models import Attachment

    s = SessionLocal()
    stored = s.query(Attachment).get(fid).stored_name
    s.close()
    assert stored.startswith(fid) and os.sep not in stored and "/" not in stored and ".." not in stored
    assert r.json()["name"] == "x.exe"  # only the last part of the name is kept


def test_files_are_owner_only_and_expire(client, auth, other):
    fid = client.post(
        "/files/upload", files={"file": ("shot.png", io.BytesIO(b"png"), "image/png")}, headers=auth
    ).json()["file_id"]
    assert client.get(f"/files/{fid}", headers=other).status_code == 403
    assert client.get(f"/files/{fid}", headers=auth).status_code == 200
    from app.api import files

    assert files.purge_old(now=time.time() + files.RETENTION_SECONDS + 10) >= 1
    assert client.get(f"/files/{fid}", headers=auth).status_code == 404


def test_websocket_refuses_without_valid_token(client, device):
    from starlette.websockets import WebSocketDisconnect

    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(f"/ws/{device.id}?token=not-a-token&client=mobile") as ws:
            ws.receive_text()
