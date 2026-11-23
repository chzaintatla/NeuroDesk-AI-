"""Phase 7: Antigravity / Claude / Claude Code from the chat. The PC is played by the test (it answers each
dispatched step with the agent's JSON)."""

import json

import pytest

from app.database.models import Command, PermissionRequest
from app.security import permission_service
from app.services import device_state_service


@pytest.fixture(autouse=True)
def allow(db, user):
    permission_service.set_mode(db, user.id, "terminal", "always_allow")
    permission_service.set_mode(db, user.id, "applications", "always_allow")


class Chat:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]

    def say(self, text):
        r = self.client.post(
            f"/conversations/{self.conv}/messages",
            json={"content": text, "device_id": self.device.id},
            headers=self.auth,
        )
        assert r.status_code == 200, r.text
        return r.json()

    def last_task(self):
        self.db.expire_all()
        cmds = self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id.desc()).all()
        return next((c for c in cmds if '"agent_type": "dev_app"' in (c.execution_plan or "")), None)

    def plan(self):
        return json.loads(self.last_task().execution_plan)

    def pc(self, result, status="completed", task=None):
        task = task or self.last_task()
        r = self.client.put(
            f"/commands/{task.id}/status", json={"status": status, "output": json.dumps(result)}, headers=self.auth
        )
        assert r.status_code == 200, r.text

    def last(self):
        msgs = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [m for m in msgs if m["role"] == "assistant"][-1]


@pytest.fixture()
def chat(client, auth, db, device):
    return Chat(client, auth, db, device)


def test_open_app(chat):
    chat.say("open antigravity")
    assert chat.plan()["op"] == "open_app" and chat.plan()["app"] == "antigravity"
    chat.pc({"ok": True, "verified": True})
    assert chat.last()["content"] == "Antigravity is open."


def test_open_claude_unverified_says_so(chat):
    chat.say("open claude")
    assert chat.plan()["app"] == "claude_desktop"
    chat.pc({"ok": True, "verified": False})
    assert "hasn't appeared" in chat.last()["content"]


def test_open_folder_by_path_and_remember_project(chat):
    chat.say(r"open F:\Projects\shop in antigravity")
    p = chat.plan()
    assert p["op"] == "open_folder" and p["folder"] == r"F:\Projects\shop" and p["tool"] == "application"
    chat.pc({"ok": True, "verified": True, "folder": r"F:\Projects\shop"})
    assert chat.last()["meta"]["kind"] == "dev_project"
    # the follow-up needs no folder: it is this chat's project
    chat.say("run this prompt in antigravity: build a complete login and signup page")
    p = chat.plan()
    assert (
        p["op"] == "prompt"
        and p["folder"] == r"F:\Projects\shop"
        and p["prompt"] == "build a complete login and signup page"
    )
    assert p["tool"] == "terminal"  # an AI agent editing code: the terminal permission applies


def test_folder_by_name_asks_when_several(chat):
    chat.say("open my shop project in antigravity")
    assert chat.plan()["op"] == "find_folders" and chat.plan()["name"] == "shop"
    chat.pc({"ok": True, "folders": [r"D:\work\shop", r"F:\old\shop"]})
    ask = chat.last()
    assert ask["meta"]["options"] == [r"D:\work\shop", r"F:\old\shop"]
    chat.say("the second one")
    assert chat.plan()["op"] == "open_folder" and chat.plan()["folder"] == r"F:\old\shop"


def test_folder_by_name_single_match_continues(chat):
    chat.say("open the blog folder in claude")
    chat.pc({"ok": True, "folders": [r"D:\blog"]})
    p = chat.plan()
    assert p["op"] == "open_folder" and p["app"] == "claude_desktop" and p["folder"] == r"D:\blog"


def test_this_folder_uses_pc_state(chat, db, device):
    device_state_service.merge_state(db, device.id, {"last_folder": r"E:\apps\crm"})
    chat.say("open this folder in antigravity")
    assert chat.plan()["folder"] == r"E:\apps\crm"


def test_no_folder_known_asks(chat):
    chat.say("open this folder in antigravity")
    assert "Which folder" in chat.last()["content"]


def test_which_folder_has_a_browse_button_and_a_picked_path_carries_on(chat):
    chat.say("run this prompt in antigravity: add a dark mode toggle")
    ask = chat.last()
    assert "Which folder" in ask["content"] and ask["meta"]["options"] == ["Browse folders on my PC"]
    chat.say(r"F:\Projects\shop")  # what the phone's folder picker sends
    p = chat.plan()
    assert p["op"] == "prompt" and p["folder"] == r"F:\Projects\shop" and p["prompt"] == "add a dark mode toggle"


def test_a_picked_drive_root_keeps_its_slash(chat):
    chat.say("open this folder in antigravity")
    chat.say("D:\\")
    assert chat.plan()["op"] == "open_folder" and chat.plan()["folder"] == "D:\\"


def test_a_name_that_is_not_found_offers_the_picker(chat):
    chat.say("open my zzz project in antigravity")
    chat.pc({"ok": True, "folders": []})
    assert chat.last()["meta"]["options"] == ["Browse folders on my PC"]
    chat.say(r"E:\zzz")
    assert chat.plan()["folder"] == r"E:\zzz"


def test_antigravity_prompt_is_honest_about_progress_and_changes(chat):
    chat.say(r"open F:\shop in antigravity")
    chat.pc({"ok": True, "verified": True, "folder": r"F:\shop"})
    chat.say("in antigravity, add a dark mode toggle")
    chat.pc({"ok": True, "submitted": True, "folder": r"F:\shop", "since": 1000.0, "window_verified": True})
    text = chat.last()["content"]
    assert "doesn't report its progress" in text and "what changed" in text
    chat.say("what changed?")
    assert chat.plan()["op"] == "changes" and chat.plan()["since"] == 1000.0
    chat.pc({"ok": True, "changed_files": ["src/theme.ts"], "running": True})
    assert "src/theme.ts" in chat.last()["content"]


def test_claude_code_result_and_continue_resumes_session(chat):
    chat.say(r"ask claude code to add signup validation in F:\shop")
    p = chat.plan()
    assert p["app"] == "claude_code" and p["folder"] == r"F:\shop" and p["resume"] is None
    chat.pc(
        {
            "ok": True,
            "result": "Added validation.",
            "session_id": "sess-1",
            "cost_usd": 0.31,
            "turns": 7,
            "changed_files": ["src/signup.tsx"],
            "denied": ["Bash"],
            "folder": r"F:\shop",
        }
    )
    last = chat.last()
    assert (
        "Added validation." in last["content"]
        and "src/signup.tsx" in last["content"]
        and "Not allowed" in last["content"]
    )
    chat.say("continue the task in that project")
    p = chat.plan()
    assert p["op"] == "prompt" and p["resume"] == "sess-1" and p["folder"] == r"F:\shop"


def test_not_installed_is_reported(chat):
    chat.say(r"ask claude code to fix the tests in F:\shop")
    chat.pc(
        {
            "ok": False,
            "code": "not_installed",
            "error": "Claude Code (the `claude` command) is not installed on this PC.",
        },
        status="failed",
    )
    assert "not installed" in chat.last()["content"]


def test_permission_question_is_answered_honestly(chat):
    chat.say("tell me if the application asks for permission")
    text = chat.last()["content"]
    assert "Claude Code" in text and "Antigravity" in text and "UAC" in text


def test_external_permission_relay_allow_and_deny(chat, client, auth, db):
    chat.say(r"ask claude code to clean the build in F:\shop")
    task = chat.last_task()
    task.status = "running"
    db.commit()
    r = client.post(
        f"/commands/{task.id}/external-permission",
        json={"app": "Claude Code", "action": "Bash", "detail": '{"command": "rm -rf build"}'},
        headers=auth,
    )
    assert r.status_code == 200
    rid = r.json()["request_id"]
    assert client.get(f"/permissions/requests/{rid}", headers=auth).json()["status"] == "pending"
    assert rid in [p["id"] for p in client.get("/permissions/requests/pending", headers=auth).json()]
    db.expire_all()
    assert db.query(Command).get(task.id).status == "awaiting_permission"

    r = client.post(f"/permissions/requests/{rid}/respond", json={"decision": "deny"}, headers=auth)
    assert r.status_code == 200 and r.json()["status"] == "denied"
    db.expire_all()
    assert db.query(Command).get(task.id).status == "running"  # the run goes on without that action; nothing re-sent
    assert client.get(f"/permissions/requests/{rid}", headers=auth).json()["status"] == "denied"

    rid2 = client.post(
        f"/commands/{task.id}/external-permission", json={"app": "Claude Code", "action": "Edit"}, headers=auth
    ).json()["request_id"]
    assert (
        client.post(f"/permissions/requests/{rid2}/respond", json={"decision": "allow_once"}, headers=auth).json()[
            "status"
        ]
        == "allowed_once"
    )


def test_external_permission_expires(client, auth, db, user, device):
    from datetime import datetime, timedelta

    cmd = Command(user_id=user.id, device_id=device.id, command="x", status="running")
    db.add(cmd)
    db.commit()
    rid = client.post(
        f"/commands/{cmd.id}/external-permission", json={"app": "Claude Code", "action": "Bash"}, headers=auth
    ).json()["request_id"]
    req = db.query(PermissionRequest).get(rid)
    req.expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.commit()
    assert client.get(f"/permissions/requests/{rid}", headers=auth).json()["status"] == "expired"


def test_external_permission_refused_for_finished_task(client, auth, db, user, device):
    cmd = Command(user_id=user.id, device_id=device.id, command="x", status="completed")
    db.add(cmd)
    db.commit()
    assert (
        client.post(
            f"/commands/{cmd.id}/external-permission", json={"app": "Claude Code", "action": "Bash"}, headers=auth
        ).status_code
        == 409
    )


def test_progress_is_recorded(client, auth, db, user, device):
    from app.services.event_service import events_for

    cmd = Command(user_id=user.id, device_id=device.id, command="x", status="running")
    db.add(cmd)
    db.commit()
    assert (
        client.post(
            f"/commands/{cmd.id}/progress", json={"text": "Claude Code: Edit src/a.ts"}, headers=auth
        ).status_code
        == 200
    )
    assert any("Edit src/a.ts" in e["message"] for e in events_for(db, cmd.id))


def test_coding_prompt_mentioning_messages_is_not_email(chat):
    chat.say(r"run this prompt in antigravity: build a page that shows the user's messages F:\shop")
    assert chat.plan()["op"] == "prompt"
