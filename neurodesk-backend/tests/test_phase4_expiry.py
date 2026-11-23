"""Phase 4: unanswered approvals expire (and their task is cancelled, never run late); stuck tasks time out."""

import asyncio
from datetime import datetime, timedelta

from app.database.models import Command, PermissionRequest
from app.services import sweeper


def _ask(db, user, device, minutes_left):
    cmd = Command(user_id=user.id, device_id=device.id, command="delete old files", status="awaiting_permission")
    db.add(cmd)
    db.commit()
    req = PermissionRequest(
        user_id=user.id,
        command_id=cmd.id,
        category="files",
        risk_level="high",
        status="pending",
        expires_at=datetime.utcnow() + timedelta(minutes=minutes_left),
    )
    db.add(req)
    db.commit()
    return cmd, req


def test_expired_request_cannot_be_allowed(client, auth, db, user, device):
    cmd, req = _ask(db, user, device, -1)
    r = client.post(f"/permissions/requests/{req.id}/respond", json={"decision": "allow_once"}, headers=auth)
    assert r.status_code == 410
    db.refresh(cmd)
    db.refresh(req)
    # a late answer expires the request on the spot (as the sweeper would) and cancels the task: never sent to the PC
    assert req.status == "expired" and cmd.status == "cancelled"
    pending = client.get("/permissions/requests/pending", headers=auth).json()
    assert req.id not in [p["id"] for p in pending]


def test_live_request_still_listed(client, auth, db, user, device):
    _, req = _ask(db, user, device, 10)
    assert req.id in [p["id"] for p in client.get("/permissions/requests/pending", headers=auth).json()]


def test_sweep_expires_request_and_cancels_task(db, user, device):
    cmd, req = _ask(db, user, device, -1)
    _, fresh = _ask(db, user, device, 10)
    expired = asyncio.run(sweeper.expire_requests(db, datetime.utcnow()))
    db.refresh(cmd)
    db.refresh(req)
    db.refresh(fresh)
    assert req.id in expired and fresh.id not in expired
    assert req.status == "expired" and cmd.status == "cancelled" and fresh.status == "pending"


def test_sweep_times_out_stuck_task(db, user, device):
    old = Command(
        user_id=user.id,
        device_id=device.id,
        command="x",
        status="running",
        created_at=datetime.utcnow() - timedelta(hours=3),
    )
    new = Command(user_id=user.id, device_id=device.id, command="y", status="running")
    db.add_all([old, new])
    db.commit()
    ids = asyncio.run(sweeper.time_out_tasks(db, datetime.utcnow()))
    db.refresh(old)
    db.refresh(new)
    assert old.id in ids and old.status == "failed" and new.status == "running"
