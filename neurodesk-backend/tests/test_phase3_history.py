"""Phase 3: versioned migrations ran, a resent message is not run twice, and a task the PC was running
when it disconnected shows as interrupted."""

import asyncio

from sqlalchemy import inspect

from app.database.db import engine
from app.database.models import Command
from app.services import dispatch_service


def test_migrations_applied():
    insp = inspect(engine)
    assert "alembic_version" in insp.get_table_names()
    assert "client_message_id" in {c["name"] for c in insp.get_columns("messages")}
    assert "expires_at" in {c["name"] for c in insp.get_columns("permission_requests")}
    from alembic.config import Config
    from alembic.script import ScriptDirectory
    from app.database.migrations import _DIR

    cfg = Config()
    cfg.set_main_option("script_location", str(_DIR))
    head = ScriptDirectory.from_config(cfg).get_current_head()  # whatever the newest migration is
    with engine.connect() as c:
        assert c.exec_driver_sql("select version_num from alembic_version").scalar() == head


def test_resent_message_runs_once(client, auth, device):
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    body = {"content": "open notepad", "device_id": device.id, "client_message_id": "m-123"}
    first = client.post(f"/conversations/{conv}/messages", json=body, headers=auth)
    second = client.post(f"/conversations/{conv}/messages", json=body, headers=auth)
    assert first.status_code == 200 and second.status_code == 200
    assert first.json()["command"]["id"] == second.json()["command"]["id"]
    msgs = client.get(f"/conversations/{conv}/messages", headers=auth).json()["messages"]
    assert [m["content"] for m in msgs if m["role"] == "user"] == ["open notepad"]


def test_same_client_id_in_other_chat_is_separate(client, auth, device):
    a = client.post("/conversations", json={}, headers=auth).json()["id"]
    b = client.post("/conversations", json={}, headers=auth).json()["id"]
    body = {"content": "open notepad", "device_id": device.id, "client_message_id": "same"}
    ra = client.post(f"/conversations/{a}/messages", json=body, headers=auth).json()
    rb = client.post(f"/conversations/{b}/messages", json=body, headers=auth).json()
    assert ra["command"]["id"] != rb["command"]["id"]


def test_running_task_marked_interrupted_on_disconnect(db, user, device):
    cmd = Command(user_id=user.id, device_id=device.id, command="long job", status="running")
    other = Command(user_id=user.id, device_id=device.id, command="done", status="completed")
    db.add_all([cmd, other])
    db.commit()
    ids = asyncio.run(dispatch_service.mark_interrupted(db, device.id))
    db.refresh(cmd)
    db.refresh(other)
    assert ids == [cmd.id]
    assert cmd.status == "interrupted" and other.status == "completed"
