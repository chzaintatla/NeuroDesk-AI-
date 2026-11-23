"""A schedule asks for its permissions when it is created, not when it fires (services/schedule_permissions.py)."""

import asyncio
import json
from datetime import datetime, timedelta

from app.api import schedules
from app.database.models import Command, Schedule
from app.security import permission_service

LATER = (datetime.utcnow() + timedelta(hours=3)).strftime("%H:%M")


def body(device, **extra):
    return {"action_id": "sys_restart", "device_id": device.id, "kind": "daily", "time": LATER, **extra}


def test_preview_lists_what_would_ask(client, auth, device):
    r = client.post(
        "/schedules/preview", json={"action_id": "sys_restart", "device_id": device.id}, headers=auth
    ).json()
    assert [n["category"] for n in r["needs"]] == ["system"]
    assert r["needs"][0]["risk"] == "critical" and r["needs"][0]["actions"] == ["Restart the PC"] and r["blocked"] == []


def test_nothing_to_ask_for_an_allowed_category(client, auth, device, db, user):
    permission_service.set_mode(db, user.id, "applications", "always_allow")
    r = client.post(
        "/schedules/preview",
        json={"action_id": "app_open", "params": {"name": "Notepad"}, "device_id": device.id},
        headers=auth,
    ).json()
    assert r["needs"] == [] and r["blocked"] == []


def test_a_category_set_to_never_allow_is_reported_as_blocked(client, auth, device, db, user):
    permission_service.set_mode(db, user.id, "system", "deny")
    r = client.post("/schedules/preview", json={"action_id": "sys_lock", "device_id": device.id}, headers=auth).json()
    assert r["needs"] == [] and [b["category"] for b in r["blocked"]] == ["system"]


def test_the_approval_is_stored_with_the_schedule_and_only_for_what_it_needs(client, auth, device):
    made = client.post("/schedules/", json=body(device, grants=["system", "files", "made-up"]), headers=auth).json()
    assert made["grants"] == ["system"]  # "files" is not needed by a restart, and a made-up category is ignored
    assert "_grants" not in made["params"]
    plain = client.post("/schedules/", json=body(device), headers=auth).json()
    assert plain["grants"] == []  # nothing approved: it will ask when it runs, as before


def _fire(db, schedule_id):
    s = db.query(Schedule).filter(Schedule.id == schedule_id).first()
    s.next_run_at = datetime.utcnow() - timedelta(minutes=1)
    db.commit()
    asyncio.run(schedules.tick())
    db.expire_all()
    return db.query(Command).filter(Command.id == db.query(Command.id).order_by(Command.id.desc()).first()[0]).first()


def test_an_approved_schedule_runs_by_itself_and_an_unapproved_one_waits(client, auth, device, db, user):
    approved = client.post("/schedules/", json=body(device, grants=["system"]), headers=auth).json()
    first = _fire(db, approved["id"])
    assert first.status != "awaiting_permission", first.status  # no question nobody could answer

    waiting = client.post("/schedules/", json=body(device), headers=auth).json()
    second = _fire(db, waiting["id"])
    assert second.status == "awaiting_permission"


def test_the_approval_does_not_leak_into_the_users_own_settings_or_other_tasks(client, auth, device, db, user):
    approved = client.post("/schedules/", json=body(device, grants=["system"]), headers=auth).json()
    _fire(db, approved["id"])
    assert permission_service.get_mode(db, user.id, "system") == "ask_every_time"  # the global setting is untouched
    assert permission_service.SCHEDULED_GRANTS.get() == frozenset()  # and nothing is left over for the next task
    s = db.query(Schedule).filter(Schedule.id == approved["id"]).first()
    assert json.loads(s.params_json)["_grants"] == ["system"]


def test_never_allow_still_blocks_an_approved_schedule(client, auth, device, db, user):
    approved = client.post("/schedules/", json=body(device, grants=["system"]), headers=auth).json()
    permission_service.set_mode(db, user.id, "system", "deny")  # the user changed their mind afterwards
    assert _fire(db, approved["id"]).status == "denied"
