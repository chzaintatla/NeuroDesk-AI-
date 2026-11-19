"""Phase 10: windows by app name, process safety, IDE shortcuts per version, keyboard chords, and the /apps/op routes.
The real-desktop tests use Notepad and clean up after themselves."""
import json
import subprocess
import time

import pytest
from fastapi.testclient import TestClient

from agent.main import app
from agent.services import app_inventory as ai, desktop_control as dc

LOCAL = {"host": "127.0.0.1:8002"}
WIN = {"hwnd": 11, "pid": 5, "title": "notes.txt - Notepad", "process": "notepad.exe", "state": "normal", "active": False, "exe": "", }


def test_aliases_and_matching(monkeypatch):
    wins = [WIN, {**WIN, "hwnd": 12, "title": "main.py - repo - Visual Studio Code", "process": "Code.exe", "active": True},
            {**WIN, "hwnd": 13, "title": "Notepad++ - a.txt", "process": "notepad++.exe"}]
    monkeypatch.setattr(ai, "window_list", lambda: wins)
    assert [w["hwnd"] for w in dc.find_windows("VS Code")] == [12]
    assert [w["hwnd"] for w in dc.find_windows("notepad")] == [11]            # the process, not Notepad++
    assert [w["hwnd"] for w in dc.find_windows("", hwnd=13)] == [13]
    assert dc.find_windows("nothing here") == [] and dc.find_windows("") == []


def test_window_op_acts_on_the_best_window_and_reports_the_rest(monkeypatch):
    wins = [WIN, {**WIN, "hwnd": 21, "active": True}]
    monkeypatch.setattr(ai, "window_list", lambda: wins)
    calls = []
    monkeypatch.setattr(ai, "window_action", lambda h, p, a: calls.append((h, a)) or {"ok": True, "verified": True})
    r = dc.window_op("notepad", "minimize")
    assert r["ok"] and calls == [(21, "minimize")] and r["other_windows"] == 1     # the one in front only
    calls.clear()
    dc.window_op("notepad", "close", all_windows=True)
    assert [c[0] for c in calls] == [21, 11]
    assert dc.window_op("zzz", "focus")["code"] == "not_open"


def test_snap_goes_through_window_snap(monkeypatch):
    monkeypatch.setattr(ai, "window_list", lambda: [WIN])
    seen = []
    monkeypatch.setattr(ai, "window_snap", lambda h, pos: seen.append((h, pos)) or {"ok": True, "verified": True})
    assert dc.window_op("notepad", "snap:right")["ok"] and seen == [(11, "right")]


def test_protected_processes_are_never_ended():
    for name in ("explorer", "svchost"):
        with pytest.raises(ai.AppError) as e:
            dc.kill_app(name)
        assert e.value.code in ("protected", "not_open")
    r = dc.run("app_kill", {"name": "svchost"})
    assert not r["ok"] and r["code"] in ("protected", "not_open")
    assert dc.run("app_kill", {"name": ""})["code"] == "bad_args"


def test_keyboard_chords():
    assert dc.parse_chords("ctrl+k s") == [[0x11, 0x4B], [0x53]]
    assert dc.parse_chords("ctrl+shift+`") == [[0x11, 0x10, 0xC0]]
    assert dc.parse_chords("f5") == [[0x74]]
    with pytest.raises(ai.AppError):
        dc.parse_chords("ctrl+nonsense")


def test_shortcuts_are_per_ide_and_per_version(tmp_path, monkeypatch):
    base = dc.load_shortcuts("cursor")
    assert base["toggle_chat"] == "ctrl+l" and "new_terminal" in base
    cfg = tmp_path / "s.json"
    cfg.write_text(json.dumps({"ides": {"cursor": {"shortcuts": {"toggle_chat": "ctrl+l"}, "versions": {"2.": {"shortcuts": {"toggle_chat": "ctrl+alt+l"}}, "2.5": {"shortcuts": {"toggle_chat": "ctrl+shift+l"}}}}}}))
    monkeypatch.setattr(dc, "_CONFIG", cfg)
    monkeypatch.setattr(dc, "_OVERRIDE", tmp_path / "none.json")
    assert dc.load_shortcuts("cursor", "1.9")["toggle_chat"] == "ctrl+l"
    assert dc.load_shortcuts("cursor", "2.1")["toggle_chat"] == "ctrl+alt+l"
    assert dc.load_shortcuts("cursor", "2.5.3")["toggle_chat"] == "ctrl+shift+l"      # the longest matching version wins


def test_ide_names():
    assert dc._ide_key("VS Code") == "vscode" and dc._ide_key("Cursor") == "cursor" and dc._ide_key("antigravity-ide") == "antigravity"
    with pytest.raises(ai.AppError):
        dc._ide_key("notepad")


def test_ide_command_refuses_without_a_focused_window(monkeypatch):
    monkeypatch.setattr(dc, "find_windows", lambda *a, **k: [{"hwnd": 1, "pid": 2, "title": "repo - Cursor"}])
    monkeypatch.setattr(ai, "window_action", lambda *a: {"ok": True, "verified": False})
    sent = []
    monkeypatch.setattr(dc, "send_keys", lambda s: sent.append(s))
    r = dc.ide_command("cursor", "new_terminal")
    assert not r["ok"] and r["code"] == "no_focus" and sent == []                  # no keys into a window that is not in front
    monkeypatch.setattr(ai, "window_action", lambda *a: {"ok": True, "verified": True})
    assert dc.ide_command("cursor", "new_terminal")["ok"] and sent == ["ctrl+shift+`"]
    with pytest.raises(ai.AppError):
        dc.ide_command("cursor", "format_disk")


def test_ide_task_uses_chat_shortcut_then_pastes_and_enters(monkeypatch):
    order = []
    monkeypatch.setattr(dc, "ide_command", lambda ide, cmd, folder="": order.append(("cmd", cmd)) or {"ok": True, "window": "repo - Cursor"})
    monkeypatch.setattr(dc, "paste_text", lambda t: order.append(("paste", t)))
    monkeypatch.setattr(dc, "send_keys", lambda k: order.append(("keys", k)))
    monkeypatch.setattr(dc.time, "sleep", lambda s: None)
    r = dc.ide_task("cursor", "F:\\repo", "add a README")
    assert r["ok"] and r["submitted"] and r["route"] == "ui"
    assert order == [("cmd", "toggle_chat"), ("paste", "add a README"), ("keys", "enter")]
    with pytest.raises(ai.AppError):
        dc.ide_task("cursor", "F:\\repo", "   ")


def test_antigravity_task_tries_its_chat_command_first(monkeypatch):
    from agent.tools import dev_apps
    monkeypatch.setattr(dev_apps, "antigravity_prompt", lambda f, p: {"ok": True, "submitted": True})
    assert dc.run("ide_task", {"ide": "antigravity", "folder": "F:\\r", "prompt": "x"})["route"] == "cli"
    monkeypatch.setattr(dev_apps, "antigravity_prompt", lambda f, p: {"ok": False})
    monkeypatch.setattr(dc, "ide_task", lambda *a: {"ok": True, "route": "ui"})
    assert dc.run("ide_task", {"ide": "antigravity", "folder": "F:\\r", "prompt": "x"})["route"] == "ui"


def test_apps_op_routes_and_emergency_stop():
    c = TestClient(app, headers=LOCAL)
    assert c.post("/apps/op", json={"op": "format_c"}).status_code == 400
    assert c.post("/apps/op", json={"op": "window_list"}).json()["ok"]
    c.post("/agent/stop")
    try:
        r = c.post("/apps/op", json={"op": "app_kill", "args": {"name": "notepad"}}).json()
        assert r["code"] == "stopped"
        assert c.post("/apps/op", json={"op": "window_list"}).json()["ok"]             # reading still works
    finally:
        c.post("/agent/resume")


def _notepad_hwnds():
    return {w["hwnd"] for w in ai.window_list() if w["process"].lower() == "notepad.exe"}


@pytest.mark.skipif(not ai._user32, reason="Windows only")
def test_real_notepad_window_tools():
    """Works only on the Notepad window this test opens: a Notepad the user already has open is never touched."""
    before = _notepad_hwnds()
    p = subprocess.Popen(["notepad.exe"])
    mine = None
    try:
        for _ in range(40):
            new = _notepad_hwnds() - before
            if new:
                mine = next(iter(new))
                break
            time.sleep(0.25)
        assert mine, "Notepad did not open (a desktop session is needed)"
        for action, state in (("minimize", "minimized"), ("maximize", "maximized"), ("restore", "normal")):
            r = dc.window_op("", action, hwnd=mine)
            assert r["ok"] and r["verified"], r
            assert dc.find_windows("", hwnd=mine)[0]["state"] == state
        assert dc.window_op("", "snap:left", hwnd=mine)["ok"]
        r = dc.window_op("", "close", hwnd=mine)
        assert r["ok"]
    finally:
        if mine and mine in _notepad_hwnds():
            ai.window_action(mine, 0, "close")
        subprocess.run(["taskkill", "/F", "/PID", str(p.pid)], capture_output=True)


# ---------------------------------------------------------------- reading a window and acting on it (UI Automation)

def test_ui_tree_by_name_needs_an_open_app(monkeypatch):
    monkeypatch.setattr(dc, "find_windows", lambda *a, **k: [])
    r = dc.run("ui_tree", {"name": "Nothing Here"})
    assert not r["ok"] and r["code"] == "not_open"
    assert dc.run("ui_tree", {"hwnd": 0})["code"] == "no_window"
    assert dc.run("ui_act", {"hwnd": 5, "element": 9, "action": "click"})["code"] == "stale"       # act only on what was just read


@pytest.mark.skipif(not ai._user32, reason="Windows only")
def test_real_notepad_is_read_and_typed_into_exactly():
    """On the Notepad this test opens (a Notepad the user has open is never touched): the controls are listed, text is entered exactly
    (letters were once lost and reordered with key-by-key input), Urdu works, and the box's value shows what was typed."""
    before = _notepad_hwnds()
    p = subprocess.Popen(["notepad.exe"])
    mine = None
    try:
        for _ in range(40):
            new = _notepad_hwnds() - before
            if new:
                mine = next(iter(new))
                break
            time.sleep(0.25)
        assert mine, "Notepad did not open (a desktop session is needed)"
        time.sleep(1.0)
        tree = dc.ui_tree(mine)
        assert tree["ok"] and tree["hwnd"] == mine and "Notepad" in tree["title"] and tree["elements"]
        assert all({"id", "type", "name", "enabled"} <= e.keys() for e in tree["elements"])
        doc = next(e for e in tree["elements"] if e["type"] == "Document")
        want = "hello world اردو 123"
        for _ in range(4):                                                         # Windows sometimes refuses to move the front window: then nothing is typed (safe), so ask again
            r = dc.ui_act(mine, doc["id"], "type", want)
            if r.get("code") != "no_focus":
                break
            time.sleep(1.0)
        assert r["ok"], r
        after = dc.ui_tree(mine)
        assert next(e for e in after["elements"] if e["type"] == "Document").get("value") == want
        with pytest.raises(ai.AppError):
            dc.ui_act(mine, doc["id"], "type", "x" * 2001)
        with pytest.raises(ai.AppError):
            dc.ui_act(mine, doc["id"], "dance")
        menu = next(e for e in after["elements"] if e["type"] == "MenuItem" and e["name"] == "File")
        assert dc.ui_act(mine, menu["id"], "click")["ok"]                         # a click works and the window changes
        again = dc.ui_tree(mine)
        assert [e["name"] for e in again["elements"]] != [e["name"] for e in after["elements"]]
    finally:
        if mine and mine in _notepad_hwnds():
            ai.window_action(mine, 0, "close")
            time.sleep(0.8)
        subprocess.run(["taskkill", "/F", "/PID", str(p.pid)], capture_output=True)
