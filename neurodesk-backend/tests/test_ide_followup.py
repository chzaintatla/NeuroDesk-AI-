"""Phase 10 leftover: after a task is typed into Cursor / VS Code / Antigravity, NeuroDesk watches the project's files (the IDE tells nobody when
its agent is done) and reports progress, finish, silence and a closed IDE. The PC's answers are played by the test."""

import asyncio
import json

import pytest

from app.database.models import Command, Conversation, Message
from app.services import app_chat, dev_chat

CTX = {"app": "cursor", "folder": "F:\proj", "since": 1000.0}


@pytest.fixture()
def conv(db, user):
    c = Conversation(user_id=user.id, title="t")
    db.add(c)
    db.commit()
    return c


@pytest.fixture()
def scheduled(monkeypatch):
    got = []
    monkeypatch.setattr(dev_chat, "schedule_follow_up", lambda ctx, delay: got.append((ctx, delay)))
    return got


def look(db, user, device, conv, purpose_extra, data):
    """One answer from the PC to a "changes" look."""
    purpose = {
        "kind": "changes_followup",
        **CTX,
        "user_id": user.id,
        "device_id": device.id,
        "conv_id": conv.id,
        "n": 0,
        "last": 0,
        "quiet": 0,
        **purpose_extra,
    }
    plan = {"agent_type": "dev_app", "op": "changes", "purpose": purpose}
    cmd = Command(
        user_id=user.id,
        device_id=device.id,
        command="look",
        status="completed",
        conversation_id=conv.id,
        execution_plan=json.dumps(plan),
    )
    db.add(cmd)
    db.commit()
    asyncio.run(dev_chat.on_result(db, cmd, "completed", json.dumps(data)))
    db.expire_all()
    msgs = (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant")
        .order_by(Message.id)
        .all()
    )
    return msgs[-1].content if msgs else None


def test_progress_is_reported_and_the_next_look_is_planned(db, user, device, conv, scheduled):
    text = look(db, user, device, conv, {}, {"ok": True, "changed_files": ["a.py", "b.py"], "running": True})
    assert "Cursor is working: 2 file(s) changed so far" in text and "`a.py`" in text
    ctx, delay = scheduled[0]
    assert (
        delay == dev_chat.FOLLOW_UP_EVERY
        and ctx["n"] == 1
        and ctx["last"] == 2
        and ctx["quiet"] == 0
        and ctx["app"] == "cursor"
    )


def test_nothing_changed_yet_is_silent_but_keeps_watching(db, user, device, conv, scheduled):
    before = db.query(Message).filter(Message.conversation_id == conv.id).count()
    look(db, user, device, conv, {}, {"ok": True, "changed_files": [], "running": True})
    assert db.query(Message).filter(Message.conversation_id == conv.id).count() == before
    assert scheduled and scheduled[0][0]["n"] == 1


def test_two_quiet_looks_after_changes_mean_finished(db, user, device, conv, scheduled):
    files = ["a.py", "b.py"]
    look(db, user, device, conv, {"last": 2, "quiet": 0}, {"ok": True, "changed_files": files, "running": True})
    assert scheduled[-1][0]["quiet"] == 1  # first quiet look: keep watching
    text = look(
        db, user, device, conv, {"last": 2, "quiet": 1, "n": 1}, {"ok": True, "changed_files": files, "running": True}
    )
    assert "looks finished" in text and "2 file(s) changed" in text and len(scheduled) == 1  # no further look


def test_new_changes_reset_the_quiet_count(db, user, device, conv, scheduled):
    look(
        db, user, device, conv, {"last": 2, "quiet": 1}, {"ok": True, "changed_files": ["a", "b", "c"], "running": True}
    )
    assert scheduled[-1][0]["quiet"] == 0 and scheduled[-1][0]["last"] == 3


def test_it_gives_up_after_the_time_limit_and_says_what_it_saw(db, user, device, conv, scheduled):
    text = look(
        db, user, device, conv, {"n": dev_chat.FOLLOW_UP_MAX - 1}, {"ok": True, "changed_files": [], "running": True}
    )
    assert "no file changes" in text and "waiting for you" in text and not scheduled
    text = look(
        db,
        user,
        device,
        conv,
        {"n": dev_chat.FOLLOW_UP_MAX - 1, "last": 3, "quiet": 0},
        {"ok": True, "changed_files": ["a", "b", "c"], "running": True},
    )
    assert "stopped watching" in text and "3 file(s)" in text and not scheduled


def test_a_closed_ide_with_no_changes_stops_the_watch(db, user, device, conv, scheduled):
    text = look(db, user, device, conv, {}, {"ok": True, "changed_files": [], "running": False})
    assert "not open any more" in text and not scheduled


def test_a_pc_that_does_not_answer_ends_the_watch_quietly(db, user, device, conv, scheduled):
    before = db.query(Message).filter(Message.conversation_id == conv.id).count()
    look(db, user, device, conv, {}, {"ok": False, "error": "no answer"})
    assert not scheduled


def test_many_files_are_summarised(db, user, device, conv, scheduled):
    text = look(
        db, user, device, conv, {}, {"ok": True, "changed_files": [f"f{i}.py" for i in range(30)], "running": True}
    )
    assert "30 file(s)" in text and "and 18 more" in text


def test_the_ide_task_result_starts_the_watch_and_saves_what_what_changed_needs(db, user, device, conv, scheduled):
    plan = {
        "agent_type": "app_op",
        "op": "ide_task",
        "args": {"ide": "cursor", "folder": "F:\proj", "prompt": "add tests"},
    }
    cmd = Command(
        user_id=user.id,
        device_id=device.id,
        command="send task",
        status="completed",
        conversation_id=conv.id,
        execution_plan=json.dumps(plan),
    )
    db.add(cmd)
    db.commit()
    data = {"ok": True, "submitted": True, "ide": "cursor", "route": "ui", "since": 1234.5, "note": "typed"}
    asyncio.run(app_chat.on_result(db, cmd, plan, "completed", data))
    db.expire_all()
    msg = (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant")
        .order_by(Message.id.desc())
        .first()
    )
    meta = json.loads(msg.meta)
    assert (
        meta["kind"] == "dev_run"
        and meta["app"] == "cursor"
        and meta["folder"] == "F:\proj"
        and meta["since"] == 1234.5
    )
    assert "check the project's files now and then" in msg.content
    ctx, delay = scheduled[0]
    assert delay == dev_chat.FOLLOW_UP_FIRST and ctx["since"] == 1234.5 and ctx["conv_id"] == conv.id and ctx["n"] == 0


def test_what_changed_works_for_cursor_too(client, auth, db, device):
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    from app.services import conversation_service

    c = db.query(Conversation).filter(Conversation.id == conv).first()
    conversation_service.add_message(
        db,
        c,
        "assistant",
        "sent",
        "result",
        None,
        {"kind": "dev_run", "app": "cursor", "folder": "F:\proj", "since": 99.0},
    )
    r = client.post(
        f"/conversations/{conv}/messages", json={"content": "what changed?", "device_id": device.id}, headers=auth
    )
    assert r.status_code == 200, r.text
    db.expire_all()
    cmd = db.query(Command).filter(Command.conversation_id == conv).order_by(Command.id.desc()).first()
    plan = json.loads(cmd.execution_plan)
    assert plan["op"] == "changes" and plan["app"] == "cursor" and plan["folder"] == "F:\proj" and plan["since"] == 99.0
