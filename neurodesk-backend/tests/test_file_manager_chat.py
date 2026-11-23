"""File management from the chat and the visual file manager. The PC is played by the test (it answers each
dispatched step with the agent's JSON)."""

import io
import json

import pytest

from app.database.models import Attachment, Command
from app.security import permission_service


@pytest.fixture(autouse=True)
def allow(db, user):
    permission_service.set_mode(db, user.id, "files", "always_allow")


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

    def tasks(self):
        self.db.expire_all()
        return [
            c
            for c in self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id).all()
            if '"agent_type": "file_op"' in (c.execution_plan or "")
        ]

    def task(self):
        return self.tasks()[-1]

    def plan(self):
        return json.loads(self.task().execution_plan)

    def pc(self, result, status="completed", task=None):
        task = task or self.task()
        r = self.client.put(
            f"/commands/{task.id}/status",
            json={"status": status, "output": json.dumps({"ok": True, **result} if status == "completed" else result)},
            headers=self.auth,
        )
        assert r.status_code == 200, r.text

    def last(self):
        msgs = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [m for m in msgs if m["role"] == "assistant"][-1]


@pytest.fixture()
def chat(client, auth, db, device):
    return Chat(client, auth, db, device)


DRIVES = {
    "drives": [
        {
            "letter": "C:",
            "path": "C:\\",
            "label": "Windows",
            "available": True,
            "total": 500 * 2**30,
            "free": 100 * 2**30,
        },
        {
            "letter": "D:",
            "path": "D:\\",
            "label": "Data",
            "available": True,
            "total": 1000 * 2**30,
            "free": 600 * 2**30,
        },
    ],
    "places": [{"name": "Documents", "path": "C:\\Users\\me\\Documents"}],
}
D_ROOT = {
    "path": "D:\\",
    "parent": None,
    "total": 3,
    "items": [
        {"name": "Projects", "path": "D:\\Projects", "kind": "folder"},
        {"name": "Backup", "path": "D:\\Backup", "kind": "folder"},
        {"name": "notes.txt", "path": "D:\\notes.txt", "kind": "file", "size": 10},
    ],
}
RESUMES = {
    "root": "D:\\",
    "complete": True,
    "results": [
        {
            "name": "Resume 2026.pdf",
            "path": "D:\\Docs\\Resume 2026.pdf",
            "kind": "file",
            "size": 2048,
            "modified": "2026-10-10T09:00:00",
        },
        {
            "name": "Resume old.pdf",
            "path": "D:\\Old\\Resume old.pdf",
            "kind": "file",
            "size": 1024,
            "modified": "2025-01-01T09:00:00",
        },
    ],
}


def test_workflow_3_natural_language_continuity(chat):
    chat.say("show my drives")
    assert chat.plan()["op"] == "list_drives" and chat.plan()["tool"] == "file"
    chat.pc(DRIVES)
    assert "Data (D:)" in chat.last()["content"] and "600.0 GB free" in chat.last()["content"]

    chat.say("open D drive")
    assert chat.plan()["op"] == "list_directory" and chat.plan()["args"]["path"] == "D:\\"
    chat.pc(D_ROOT)
    assert "1. 📁 Projects" in chat.last()["content"]

    chat.say("find my resume")
    p = chat.plan()
    assert (
        p["op"] == "search" and p["args"]["root"] == "D:\\" and p["args"]["name"] == "resume"
    )  # searches the open drive
    chat.pc(RESUMES)

    chat.say("send the second one")
    p = chat.plan()
    assert p["op"] == "send" and p["args"]["path"] == "D:\\Old\\Resume old.pdf"
    chat.pc({"file_id": "11111111-2222-3333-4444-555555555555", "name": "Resume old.pdf", "size": 1024, "sha256": "ab"})
    sent = chat.last()
    assert sent["meta"]["file_id"] == "11111111-2222-3333-4444-555555555555" and "Resume old.pdf" in sent["content"]

    chat.say("select the second one")
    chat.say("compress its parent folder")
    p = chat.plan()
    assert p["op"] == "zip" and p["args"]["path"] == "D:\\Old" and p["args"]["destination"] == "D:\\"


def test_open_folder_in_listing_and_breadcrumb_free_paths(chat):
    chat.say("open D drive")
    chat.pc(D_ROOT)
    chat.say("open Projects")
    assert chat.plan()["op"] == "list_directory" and chat.plan()["args"]["path"] == "D:\\Projects"
    chat.say(r"open D:\Backup")
    assert chat.plan()["args"]["path"] == "D:\\Backup"


def test_open_word_without_file_context_is_not_taken(chat):
    chat.say("open youtube")  # no files shown and no path: left to the rest of NeuroDesk
    assert chat.tasks() == []


def test_send_folder_asks_open_or_zip(chat):
    chat.say("open D drive")
    chat.pc(D_ROOT)
    chat.say("send Projects")
    ask = chat.last()
    assert "open it or send it as a ZIP" in ask["content"] and len(ask["meta"]["options"]) == 2
    chat.say("2")
    p = chat.plan()
    assert p["op"] == "send" and p["args"]["path"] == "D:\\Projects"


def test_send_folder_explicitly_zips(chat):
    chat.say("open D drive")
    chat.pc(D_ROOT)
    chat.say("send the Projects folder as a zip")
    assert chat.plan()["op"] == "send" and chat.plan()["args"]["path"] == "D:\\Projects"
    chat.pc(
        {
            "file_id": "11111111-2222-3333-4444-555555555555",
            "name": "Projects.zip",
            "size": 9000,
            "zip": {
                "source": "D:\\Projects",
                "files": 12,
                "skipped_count": 1,
                "skipped": [{"path": "D:\\Projects\\locked.db", "reason": "in use"}],
            },
        }
    )
    text = chat.last()["content"]
    assert "12 files" in text and "original folder was not changed" in text and "locked.db" in text


def test_send_by_name_searches_then_sends_single_match(chat):
    chat.say("send me my resume pdf")
    p = chat.plan()
    assert p["op"] == "search" and p["args"]["ext"] == "pdf" and p["args"]["root"] == "~"
    chat.pc({"root": "C:\\Users\\me", "complete": True, "results": [RESUMES["results"][0]]})
    p = chat.plan()
    assert p["op"] == "send" and p["args"]["path"] == "D:\\Docs\\Resume 2026.pdf"


def test_send_by_name_with_several_matches_asks(chat):
    chat.say("send me my resume pdf")
    chat.pc(RESUMES)
    assert "Which one should I send" in chat.last()["content"] and chat.plan()["op"] == "search"


def test_ordinal_out_of_range_and_nothing_listed(chat):
    chat.say("send the fifth one")
    assert "Nothing is listed" in chat.last()["content"]
    chat.say("open D drive")
    chat.pc(D_ROOT)
    chat.say("send the 9th one")
    assert "only 3 items" in chat.last()["content"]


def test_search_by_type_scope_and_date(chat):
    chat.say("find all pdf files about invoices in D drive")
    a = chat.plan()["args"]
    assert a["root"] == "D:\\" and a["ext"] == "pdf" and a["name"] == "invoices"
    chat.say("show files modified yesterday")
    assert chat.plan()["args"]["modified"] == "yesterday"


def test_partial_search_says_so(chat):
    chat.say("find my resume pdf")
    chat.pc({**RESUMES, "complete": False})
    assert "may be more" in chat.last()["content"]


def test_create_copy_rename(chat):
    chat.say("open D drive")
    chat.pc(D_ROOT)
    chat.say("create a new folder called Invoices")
    assert chat.plan()["op"] == "create_folder" and chat.plan()["args"] == {"parent": "D:\\", "name": "Invoices"}
    chat.say("select notes.txt")
    chat.say("copy this file to Backup")
    assert chat.plan()["op"] == "copy" and chat.plan()["args"] == {
        "source": "D:\\notes.txt",
        "destination": "D:\\Backup",
    }
    chat.say("rename it to todo.txt")
    assert chat.plan()["op"] == "rename" and chat.plan()["args"]["name"] == "todo.txt"


def test_delete_needs_confirmation(chat):
    chat.say("open D drive")
    chat.pc(D_ROOT)
    chat.say("select notes.txt")
    before = len(chat.tasks())
    chat.say("delete this file")
    assert "Recycle Bin" in chat.last()["content"] and len(chat.tasks()) == before  # nothing deleted yet
    chat.say("yes, delete it")
    assert chat.plan()["op"] == "delete" and chat.plan()["action"] == "delete"
    chat.say("yes")
    assert len(chat.tasks()) == before + 1  # the confirmation is used once


def test_failure_from_pc_is_reported(chat):
    chat.say("open D drive")
    chat.pc(
        {"ok": False, "code": "unavailable", "error": "D:\\ could not be read (The device is not ready)."},
        status="failed",
    )
    assert "not ready" in chat.last()["content"]


def test_visual_manager_browse_is_not_in_chat_but_send_is(client, auth, db, device):
    r = client.post(
        "/files/op", json={"device_id": device.id, "op": "list_directory", "args": {"path": "D:\\"}}, headers=auth
    ).json()
    assert r["conversation_id"] is None
    r = client.post(
        "/files/op", json={"device_id": device.id, "op": "send", "args": {"path": "D:\\notes.txt"}}, headers=auth
    ).json()
    assert r["conversation_id"] is not None
    msgs = client.get(f"/conversations/{r['conversation_id']}/messages", headers=auth).json()["messages"]
    assert msgs[0]["content"] == "Send notes.txt to the chat"
    assert (
        client.post("/files/op", json={"device_id": device.id, "op": "format", "args": {}}, headers=auth).status_code
        == 400
    )


def test_visual_manager_keeps_current_chat(client, auth, device):
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    r = client.post(
        "/files/op",
        json={"device_id": device.id, "op": "zip", "args": {"path": "D:\\Projects"}, "conversation_id": conv},
        headers=auth,
    ).json()
    assert r["conversation_id"] == conv


def test_visual_manager_refuses_other_users_device(client, auth, db, device):
    from app.core.security import create_access_token, hash_password
    from app.database.models import User
    import uuid

    u = User(name="X", email=f"x_{uuid.uuid4().hex[:6]}@e.com", password=hash_password("Password@123"), is_verified=1)
    db.add(u)
    db.commit()
    other = {"Authorization": f"Bearer {create_access_token({'sub': u.email})}"}
    assert (
        client.post("/files/op", json={"device_id": device.id, "op": "list_drives"}, headers=other).status_code == 404
    )


def test_delete_follows_permission_engine(client, auth, db, user, device):
    permission_service.set_mode(db, user.id, "files", "ask_every_time")
    r = client.post(
        "/files/op", json={"device_id": device.id, "op": "delete", "args": {"path": "D:\\notes.txt"}}, headers=auth
    ).json()
    assert r["status"] == "awaiting_permission"


def test_attachment_survives_and_belongs_to_the_chat(client, auth, db, device):
    r = client.post(
        "/files/op", json={"device_id": device.id, "op": "send", "args": {"path": "D:\\notes.txt"}}, headers=auth
    ).json()
    up = client.post(
        "/files/upload",
        data={"command_id": str(r["command_id"])},
        files={"file": ("notes.txt", io.BytesIO(b"hello"), "text/plain")},
        headers=auth,
    ).json()
    assert up["sha256"] == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824" and up["size"] == 5
    a = db.query(Attachment).get(up["file_id"])
    assert a.conversation_id == r["conversation_id"] and a.command_id == r["command_id"]
    info = client.get(f"/files/{up['file_id']}/info", headers=auth).json()
    assert info["available"] and info["name"] == "notes.txt"


def test_registry_file_tools_use_the_file_service():
    from app.tools import registry

    label, plan = registry.build("file.search", {"query": "cv", "ext": "pdf", "folder": "documents"}, {"state": {}})
    assert (
        plan["agent_type"] == "file_op"
        and plan["op"] == "search"
        and plan["args"]["root"] == "~\Documents"
        and plan["args"]["ext"] == "pdf"
    )
    _, plan = registry.build("folder.zip", {"path": "D:\Old"}, {"state": {}})
    assert plan["op"] == "zip" and plan["args"]["destination"] == "D:\\"
    _, plan = registry.build("folder.list", {}, {"state": {}})
    assert plan["op"] == "list_drives"
    _, plan = registry.build("file.delete", {"path": "D:\old.txt"}, {"state": {}})
    assert plan["action"] == "delete" and plan["requires_confirmation"]
    for bad in ("C:\\", "C:\Windows"):
        try:
            registry.build("file.delete", {"path": bad}, {"state": {}})
            raise AssertionError("should refuse")
        except registry.ToolError as e:
            assert e.code == "BLOCKED"


def test_file_manager_by_name_shows_the_pcs_storage_not_an_app(chat):
    for words in (
        "open file manager",
        "open the file explorer",
        "Open File Manager please",
        "show my files",
        "open local storage",
        "file manager kholo",
    ):
        chat.say(words)
        assert chat.plan()["op"] == "list_drives" and chat.plan()["tool"] == "file", words
    chat.pc(DRIVES)
    assert "Data (D:)" in chat.last()["content"]  # both drives are shown in the chat, to work in


def test_a_usual_folder_opens_in_the_file_view_even_with_a_browser_in_use(chat, db):
    from app.database.models import Conversation

    conv = db.query(Conversation).filter(Conversation.id == chat.conv).first()
    conv.browser_install_id, conv.browser_device_id, conv.browser_label = (
        "inst-1",
        chat.device.id,
        "Chrome · Work (me@company.com)",
    )
    db.commit()  # a browser profile is already in use in this chat: "downloads" used to go to the browser
    for words, path in (
        ("open downloads in C drive", "~\\Downloads"),
        ("open C drive downloads", "~\\Downloads"),
        ("open the downloads folder", "~\\Downloads"),
        ("show documents", "~\\Documents"),
        ("open downloads in file manager", "~\\Downloads"),
        ("open downloads on F drive", "F:\\Downloads"),
    ):
        chat.say(words)
        assert (
            chat.plan()["op"] == "list_directory"
            and chat.plan()["args"]["path"] == path
            and chat.plan()["tool"] == "file"
        ), words


def test_browser_words_keep_downloads_in_the_browser(chat):
    from app.services import file_chat

    assert (
        file_chat.handle_manager.__name__
    )  # the guard is in the function: a browser is named, so it does not take the request
    import asyncio

    assert asyncio.run(file_chat.handle_manager(None, None, 1, "open downloads in chrome", object(), "mobile")) is None
    assert (
        asyncio.run(file_chat.handle_manager(None, None, 1, "open the browser downloads", object(), "mobile")) is None
    )
