"""Applications on the PC: the stored list and its refresh, running apps, opening an app and arranging a window — from
the Applications screen (REST) and from the chat. The PC is played by the test (it answers each app step with the
agent's JSON); the agent's own discovery runs on a real PC in neurodesk_agent/tests/test_app_inventory.py."""

import json

import pytest

from app.database.models import Command, Device, User
from app.security import permission_service
from app.websocket.manager import manager


@pytest.fixture(autouse=True)
def online(monkeypatch, db, user):
    state = {"on": True}
    monkeypatch.setattr(manager, "is_device_online", lambda device_id: state["on"])
    for cat in ("applications", "browser", "terminal"):
        permission_service.set_mode(db, user.id, cat, "always_allow")
    return state


def app(name, app_id, **kw):
    return {
        "app_id": app_id,
        "name": name,
        "publisher": kw.get("publisher"),
        "version": kw.get("version"),
        "type": kw.get("type", "desktop"),
        "scope": "machine",
        "source": "start_menu+registry",
        "category": kw.get("category", "Other"),
        "install_location": kw.get("loc"),
        "launch": None if kw.get("no_launch") else {"kind": "shell_appsfolder", "target": name},
        "capabilities": {"launch": not kw.get("no_launch"), "windows": True, "automation": False},
        "adapter": kw.get("adapter"),
        "limitations": [],
        "duplicate_name": kw.get("dup", False),
    }


APPS = [
    app(
        "Visual Studio Code",
        "a" * 16,
        publisher="Microsoft",
        version="1.95",
        category="Development",
        adapter={"key": "vscode"},
    ),
    app("Notepad", "b" * 16, type="packaged", category="Productivity"),
    app("Tool", "c" * 16, version="1.0", loc="C:\\A\\Tool", dup=True),
    app("Tool", "d" * 16, version="2.0", loc="C:\\B\\Tool", dup=True),
    app("Driver Pack", "e" * 16, no_launch=True),
]
RUNNING = [
    {
        "name": "Visual Studio Code",
        "app_id": "a" * 16,
        "exe": "C:\\Code.exe",
        "installed_match": True,
        "category": "Development",
        "active": True,
        "window_count": 2,
        "pids": [40],
        "windows": [
            {
                "hwnd": 101,
                "pid": 40,
                "title": "main.dart - neurodesk_mobile - Visual Studio Code",
                "state": "normal",
                "active": True,
            },
            {
                "hwnd": 102,
                "pid": 40,
                "title": "browser_chat.py - neurodesk-backend - Visual Studio Code",
                "state": "maximized",
                "active": False,
            },
        ],
    },
    {
        "name": "Notepad",
        "app_id": "b" * 16,
        "exe": "C:\\Notepad.exe",
        "installed_match": True,
        "category": "Productivity",
        "active": False,
        "window_count": 1,
        "pids": [50],
        "windows": [{"hwnd": 201, "pid": 50, "title": "Untitled - Notepad", "state": "normal", "active": False}],
    },
]


class PC:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device

    def app_tasks(self):
        self.db.expire_all()
        return [
            c
            for c in self.db.query(Command).order_by(Command.id).all()
            if '"agent_type": "app_op"' in (c.execution_plan or "")
        ]

    def last_plan(self):
        return json.loads(self.app_tasks()[-1].execution_plan)

    def answer(self, result, ok=True, task=None):
        task = task or self.app_tasks()[-1]
        status = "completed" if ok else "failed"
        r = self.client.put(
            f"/commands/{task.id}/status",
            json={"status": status, "output": json.dumps({"ok": ok, **result})},
            headers=self.auth,
        )
        assert r.status_code == 200, r.text

    def get(self, path):
        return self.client.get(f"/devices/{self.device.id}{path}", headers=self.auth)

    def post(self, path, body=None):
        return self.client.post(f"/devices/{self.device.id}{path}", json=body or {}, headers=self.auth)

    def load(self, apps=APPS):
        r = self.post("/applications/discover")
        assert r.status_code == 200, r.text
        self.answer({"applications": apps, "count": len(apps)})


@pytest.fixture()
def pc(client, auth, db, device):
    return PC(client, auth, db, device)


def test_never_discovered_then_refresh_fills_the_list(pc):
    r = pc.get("/applications").json()
    assert r["status"] == "never" and r["applications"] == [] and r["device_online"]
    first = pc.post("/applications/discover").json()
    again = pc.post("/applications/discover").json()
    assert first["command_id"] == again["command_id"]  # one discovery at a time
    assert pc.get("/applications").json()["status"] == "refreshing"
    assert pc.last_plan()["op"] == "installed" and pc.last_plan()["agent_type"] == "app_op"
    pc.answer({"applications": APPS, "count": 5})
    r = pc.get("/applications").json()
    assert r["status"] == "ready" and r["refreshed_at"] and len(r["applications"]) == 5
    code = next(a for a in r["applications"] if a["name"] == "Visual Studio Code")
    assert (
        code["version"] == "1.95"
        and code["publisher"] == "Microsoft"
        and code["launchable"]
        and code["category"] == "Development"
    )
    assert next(a for a in r["applications"] if a["name"] == "Notepad")["version"] is None  # nothing invented
    tools = [a for a in r["applications"] if a["name"] == "Tool"]
    assert len(tools) == 2 and all(t["duplicate_name"] for t in tools)


def test_failed_refresh_keeps_the_previous_list_and_says_why(pc):
    pc.load()
    pc.post("/applications/discover")
    pc.answer({"code": "error", "error": "Get-StartApps timed out"}, ok=False)
    r = pc.get("/applications").json()
    assert r["status"] == "failed" and "timed out" in r["error"] and len(r["applications"]) == 5


def test_uninstalled_apps_disappear_on_refresh(pc):
    pc.load()
    pc.load(APPS[:2])
    assert [a["name"] for a in pc.get("/applications").json()["applications"]] == ["Notepad", "Visual Studio Code"]


def test_offline_pc_keeps_cached_list_and_refuses_new_steps(pc, online):
    pc.load()
    online["on"] = False
    r = pc.get("/applications").json()
    assert not r["device_online"] and len(r["applications"]) == 5
    bad = pc.post("/applications/discover")
    assert bad.status_code == 409 and bad.json()["detail"]["code"] == "pc_offline"


def test_other_users_cannot_see_or_control_the_pc(pc, client, db):
    pc.load()
    other = User(email="other_apps@example.com", password="x", name="Other", is_verified=1)
    db.add(other)
    db.commit()
    from app.core.security import create_access_token

    h = {"Authorization": f"Bearer {create_access_token({'sub': other.email})}"}
    assert client.get(f"/devices/{pc.device.id}/applications", headers=h).status_code in (401, 404)
    assert client.post(f"/devices/{pc.device.id}/applications/{'a' * 16}/launch", json={}, headers=h).status_code in (
        401,
        404,
    )


def test_launch_only_listed_apps_with_a_launch_target(pc):
    pc.load()
    assert pc.post("/applications/0123456789abcdef/launch").status_code == 404
    assert pc.post(f"/applications/{'e' * 16}/launch").json()["detail"]["code"] == "no_launch_target"
    r = pc.post(f"/applications/{'b' * 16}/launch").json()
    p = pc.last_plan()
    assert (
        p["op"] == "launch"
        and p["args"] == {"app_id": "b" * 16, "new_instance": False}
        and "path" not in json.dumps(p["args"])
    )
    pc.answer(
        {"verified": True, "app": {"app_id": "b" * 16, "name": "Notepad"}, "window": {"title": "Untitled - Notepad"}}
    )
    assert pc.get(f"/applications/{'b' * 16}").json()["last_launched_at"]


def test_running_and_window_actions_validated(pc):
    pc.load()
    pc.post("/applications/running")
    pc.answer({"running": RUNNING})
    r = pc.get("/applications/running").json()
    assert r["observed_at"] and r["running"][0]["window_count"] == 2
    d = pc.get(f"/applications/{'a' * 16}").json()
    assert len(d["running"]) == 1 and len(d["running"][0]["windows"]) == 2
    assert pc.post("/applications/windows/action", {"hwnd": 101, "pid": 40, "action": "format_disk"}).status_code == 422
    assert pc.post("/applications/windows/action", {"hwnd": -1, "pid": 40, "action": "minimize"}).status_code == 422
    pc.post("/applications/windows/action", {"hwnd": 101, "pid": 40, "action": "minimize", "title": "main.dart"})
    assert pc.last_plan()["args"] == {"hwnd": 101, "pid": 40, "action": "minimize"}


def test_old_name_only_snapshot_never_replaces_the_rich_list(pc):
    pc.load()
    r = pc.client.put(
        f"/devices/{pc.device.id}/inventory",
        json={"os_name": "Windows", "installed_applications": ["Name   Id   Version", "-----"], "terminals": []},
        headers=pc.auth,
    )
    assert r.status_code == 200
    assert len(pc.get("/applications").json()["applications"]) == 5


# ---------------------------------------------------------------- from the chat


class Chat(PC):
    def __init__(self, *a):
        super().__init__(*a)
        self.conv = self.client.post("/conversations", json={}, headers=self.auth).json()["id"]

    def say(self, text):
        r = self.client.post(
            f"/conversations/{self.conv}/messages",
            json={"content": text, "device_id": self.device.id},
            headers=self.auth,
        )
        assert r.status_code == 200, r.text

    def last(self):
        msgs = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [m for m in msgs if m["role"] == "assistant"][-1]


@pytest.fixture()
def chat(client, auth, db, device):
    c = Chat(client, auth, db, device)
    c.load()
    return c


def test_chat_open_app_and_verified_result(chat):
    chat.say("open notepad")
    p = chat.last_plan()
    assert p["op"] == "launch" and p["args"]["app_id"] == "b" * 16
    chat.answer(
        {"verified": True, "app": {"app_id": "b" * 16, "name": "Notepad"}, "window": {"title": "Untitled - Notepad"}}
    )
    assert 'Opened Notepad — window "Untitled - Notepad" (checked)' in chat.last()["content"]


def test_chat_open_unverified_is_not_called_success(chat):
    chat.say("open vs code")
    chat.answer(
        {
            "verified": False,
            "app": {"app_id": "a" * 16, "name": "Visual Studio Code"},
            "message": "Asked Windows to open Visual Studio Code, but no window of it appeared within 15 seconds",
        }
    )
    assert "no window of it appeared" in chat.last()["content"] and "(checked)" not in chat.last()["content"]


def test_chat_duplicate_names_ask_first(chat):
    chat.say("open tool")
    m = chat.last()
    assert "Several apps match" in m["content"]
    n = len(chat.app_tasks())
    chat.say("2")
    assert len(chat.app_tasks()) == n + 1 and chat.last_plan()["args"]["app_id"] == "d" * 16


def test_chat_window_action_resolves_against_open_windows(chat):
    chat.say("minimize notepad")
    assert chat.last_plan()["op"] == "running"
    chat.answer({"running": RUNNING})
    p = chat.last_plan()
    assert p["op"] == "window" and p["args"] == {"hwnd": 201, "pid": 50, "action": "minimize"}
    chat.answer({"verified": True, "window": {"title": "Untitled - Notepad", "state": "minimized"}})
    assert '"Untitled - Notepad" is now minimized (checked)' in chat.last()["content"]


def test_chat_several_windows_are_offered_not_guessed(chat):
    chat.say("close the vs code window")
    chat.answer({"running": RUNNING})
    assert "has 2 windows open" in chat.last()["content"]
    chat.say("2")
    assert (
        chat.last_plan()["args"] == {"hwnd": 102, "pid": 40, "action": "close"}
        and chat.last_plan()["action"] == "close"
    )
    chat.answer(
        {
            "verified": False,
            "window": {"title": "browser_chat.py", "state": "normal"},
            "message": "The window is still open — it may be asking to save.",
        }
    )
    assert "asking to save" in chat.last()["content"]


def test_chat_running_list_and_installed_question(chat):
    chat.say("show applications that are currently running")
    chat.answer({"running": RUNNING})
    assert "2 app(s) with open windows" in chat.last()["content"] and "Untitled - Notepad" in chat.last()["content"]
    chat.say("is visual studio code installed")
    assert "Yes, listed as installed" in chat.last()["content"] and "1.95" in chat.last()["content"]
    chat.say("is photoshop installed")
    assert "not in this PC's app list" in chat.last()["content"]


def test_chat_open_folder_in_vs_code_needs_a_real_path(chat):
    chat.say("open my thing in vs code")
    assert "Which folder" in chat.last()["content"]
    chat.say("open F:\\Fyp\\neurodesk_mobile in VS Code")
    p = chat.last_plan()
    assert p["op"] == "open_with" and p["args"] == {"app_id": "a" * 16, "path": "F:\\Fyp\\neurodesk_mobile"}


def test_chat_leaves_files_and_tabs_alone(chat):
    n = len(chat.app_tasks())
    chat.say("close the youtube tab")
    chat.say("open the documents folder")
    assert len(chat.app_tasks()) == n


def test_pc_connecting_refreshes_a_missing_or_stale_list(pc, db, monkeypatch):
    import asyncio
    from datetime import datetime, timedelta
    from app.database.models import SystemInventory
    from app.services import app_inventory_service as svc

    monkeypatch.setattr(svc, "AUTO_REFRESH", True)
    user = db.query(User).filter(User.id == pc.device.user_id).first()
    n = len(pc.app_tasks())
    asyncio.run(svc.refresh_if_stale(db, pc.device.id))  # never discovered: start one
    assert len(pc.app_tasks()) == n + 1
    pc.answer({"applications": APPS})
    assert asyncio.run(svc.refresh_if_stale(db, pc.device.id)) is None  # fresh: nothing
    inv = db.query(SystemInventory).filter(SystemInventory.device_id == pc.device.id).first()
    inv.apps_refreshed_at = datetime.utcnow() - timedelta(days=2)
    db.commit()
    assert asyncio.run(svc.refresh_if_stale(db, pc.device.id)) is not None  # stale: refreshed
