"""Installed / running applications and app control (agent/services/app_inventory.py). The merge and matching rules
run on controlled data; the last tests read this PC's real Start menu, registry and windows."""
import os

import pytest
from fastapi.testclient import TestClient

from agent.main import app
from agent.services import app_inventory as ai


def reg(name, **kw):
    vals = {"DisplayName": name, **kw}
    return ai.parse_registry_values(vals, kw.pop("_scope", "machine"), kw.pop("_bits", "64-bit"), kw.pop("_key", name))


def test_registry_filters_system_components_and_updates():
    assert reg("Security Update for Windows (KB5012345)") is None
    assert reg("Some Runtime", SystemComponent=1) is None
    assert reg("Office Patch", ParentKeyName="Office") is None
    assert reg("Thing", ReleaseType="Update") is None
    assert reg("") is None
    e = reg("Git", Publisher="The Git Development Community", DisplayVersion="2.47.0", InstallDate="20260110",
            InstallLocation="C:\\Program Files\\Git\\", DisplayIcon="C:\\Program Files\\Git\\git-bash.exe,0")
    assert e["version"] == "2.47.0" and e["install_date"] == "2026-01-10" and e["exe"].endswith("git-bash.exe")
    assert reg("No Date App", InstallDate="garbage")["install_date"] is None  # never invented


def test_merge_sources_types_scopes_and_missing_launch():
    registry = [
        {"name": "Visual Studio Code", "publisher": "Microsoft", "version": "1.95", "install_location": "C:\\Users\\me\\AppData\\Local\\Programs\\Microsoft VS Code",
         "exe": None, "scope": "user", "registry_view": None, "registry_key": "vscode", "install_date": None},
        {"name": "Tool", "publisher": "A", "version": "1.0", "install_location": "C:\\A\\Tool", "exe": None, "scope": "machine", "registry_view": "64-bit",
         "registry_key": "toolA", "install_date": None},
        {"name": "Tool", "publisher": "B", "version": "2.0", "install_location": "C:\\B\\Tool", "exe": None, "scope": "machine", "registry_view": "32-bit",
         "registry_key": "toolB", "install_date": None},
        {"name": "Driver Pack", "publisher": "X", "version": "3", "install_location": None, "exe": None, "scope": "machine", "registry_view": "64-bit",
         "registry_key": "drv", "install_date": None},
    ]
    start = [{"Name": "Visual Studio Code", "AppID": "{6D809377-6AF0-444B-8957-A3773F02200E}\\Microsoft VS Code\\Code.exe"},
             {"Name": "Notepad", "AppID": "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"},
             {"Name": "Tool", "AppID": "C:\\A\\Tool\\tool.exe"},
             {"Name": "Uninstall Tool", "AppID": "C:\\A\\Tool\\unins000.exe"},
             {"Name": "Tool Help", "AppID": "C:\\A\\Tool\\help.chm"}]
    apps = ai.merge(start, registry)
    names = [a["name"] for a in apps]
    assert "Uninstall Tool" not in names and "Tool Help" not in names  # not apps
    code = next(a for a in apps if a["name"] == "Visual Studio Code")
    assert code["version"] == "1.95" and code["scope"] == "user" and code["source"] == "start_menu+registry" and code["launch"]["kind"] == "shell_appsfolder"
    assert code["adapter"]["key"] == "vscode" and code["category"] == "Development"
    notepad = next(a for a in apps if a["name"] == "Notepad")
    assert notepad["type"] == "packaged" and notepad["version"] is None and notepad["publisher"] is None  # not invented
    tools = [a for a in apps if a["name"] == "Tool"]
    assert len(tools) == 2 and all(t["duplicate_name"] for t in tools) and len({t["app_id"] for t in tools}) == 2  # two installs stay two
    assert {t["version"] for t in tools} == {"1.0", "2.0"}
    drv = next(a for a in apps if a["name"] == "Driver Pack")
    assert drv["launch"] is None and not drv["capabilities"]["launch"] and "No registered way to open it" in drv["limitations"][0]
    assert drv["icon"] is None


def test_stable_ids_survive_an_update():
    a1 = ai.merge([{"Name": "Notepad", "AppID": "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"}], [])[0]
    a2 = ai.merge([{"Name": "Notepad", "AppID": "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"}], [])[0]
    assert a1["app_id"] == a2["app_id"] and len(a1["app_id"]) == 16


def test_running_window_matched_to_installed_app():
    apps = ai.merge([{"Name": "Notepad", "AppID": "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"}],
                    [{"name": "Git", "publisher": None, "version": "2", "install_location": "C:\\Program Files\\Git", "exe": None, "scope": "machine",
                      "registry_view": "64-bit", "registry_key": "git", "install_date": None}])
    np = ai.match_installed("C:\\Program Files\\WindowsApps\\Microsoft.WindowsNotepad_11.2410.21.0_x64__8wekyb3d8bbwe\\Notepad\\Notepad.exe", apps)
    assert np and np["name"] == "Notepad"
    assert ai.match_installed("C:\\Program Files\\Git\\usr\\bin\\mintty.exe", apps)["name"] == "Git"
    assert ai.match_installed("C:\\Other\\x.exe", apps) is None and ai.match_installed(None, apps) is None


def test_actions_refuse_unknown_ids_and_stale_windows(monkeypatch):
    monkeypatch.setattr(ai, "_cached", lambda: [])
    monkeypatch.setattr(ai, "get_installed_applications", lambda: {"applications": []})
    assert ai.run("launch", {"app_id": "C:\\Windows\\System32\\cmd.exe"})["code"] == "bad_args"  # never a path
    assert ai.run("launch", {"app_id": "0123456789abcdef"})["code"] == "not_installed"
    assert ai.run("window", {"hwnd": 1, "pid": 1, "action": "explode"})["code"] == "bad_args"
    monkeypatch.setattr(ai, "app_windows", lambda: [{"hwnd": 5, "pid": 10, "title": "x", "state": "normal", "active": False}])
    assert ai.run("window", {"hwnd": 5, "pid": 11, "action": "minimize"})["code"] == "no_window"  # handle reused by another process
    assert ai.run("window", {"hwnd": 6, "pid": 10, "action": "minimize"})["code"] == "no_window"


def test_launch_already_running_and_no_target(monkeypatch):
    apps = ai.merge([{"Name": "Notepad", "AppID": "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"}],
                    [{"name": "Driver Pack", "publisher": None, "version": None, "install_location": None, "exe": None, "scope": "machine",
                      "registry_view": None, "registry_key": "d", "install_date": None}])
    monkeypatch.setattr(ai, "_cached", lambda: apps)
    np, drv = (next(a for a in apps if a["name"] == n) for n in ("Notepad", "Driver Pack"))
    assert ai.run("launch", {"app_id": drv["app_id"]})["code"] == "no_launch_target"
    monkeypatch.setattr(ai, "_windows_of", lambda app: [{"name": "Notepad", "windows": [{"hwnd": 1}]}])
    r = ai.run("launch", {"app_id": np["app_id"]})
    assert r["already_running"] and r["verified"]


def test_open_with_only_existing_paths_and_supported_apps(monkeypatch, tmp_path):
    apps = ai.merge([{"Name": "Notepad", "AppID": "Microsoft.WindowsNotepad_8wekyb3d8bbwe!App"}], [])
    monkeypatch.setattr(ai, "_cached", lambda: apps)
    assert ai.run("open_with", {"app_id": apps[0]["app_id"], "path": "C:\\nope\\nowhere"})["code"] == "not_found"
    assert ai.run("open_with", {"app_id": apps[0]["app_id"], "path": str(tmp_path)})["code"] == "unsupported"


def test_endpoint_refuses_unknown_ops():
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    assert client.post("/apps/op", json={"op": "run_exe", "args": {"path": "calc.exe"}}).status_code == 400


@pytest.mark.skipif(os.name != "nt", reason="Windows only")
def test_real_inventory_and_windows_on_this_pc():
    r = ai.get_installed_applications()
    assert r["ok"] and r["count"] > 5 and r["sources"]["registry"] > 0
    assert all(len(a["app_id"]) == 16 for a in r["applications"])
    assert not any(a["name"].startswith(("Name ", "----")) for a in r["applications"])  # the old winget header rows are gone
    run = ai.get_running_applications()
    assert run["ok"] and isinstance(run["running"], list)
    assert all(g["windows"] and all(w["hwnd"] and w["pid"] for w in g["windows"]) for g in run["running"])


@pytest.mark.skipif(not os.environ.get("NEURODESK_LIVE") or os.name != "nt", reason="opens Notepad on this PC: set NEURODESK_LIVE=1")
def test_live_open_arrange_and_close_notepad():
    apps = ai.get_installed_applications()["applications"]
    np = next(a for a in apps if a["name"].lower() == "notepad")
    r = ai.launch(np["app_id"], new_instance=True)
    assert r["ok"] and r["verified"], r
    w = next(g for g in ai.get_running_applications()["running"] if g["app_id"] == np["app_id"])["windows"][-1]
    for action, state in (("minimize", "minimized"), ("restore", "normal"), ("maximize", "maximized")):
        out = ai.window_action(w["hwnd"], w["pid"], action)
        assert out["verified"] and out["window"]["state"] == state, out
    assert ai.window_action(w["hwnd"], w["pid"], "close")["verified"]  # an empty Notepad closes without asking
