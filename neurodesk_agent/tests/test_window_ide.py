import pytest
from pathlib import Path
from agent.services import app_inventory
from agent.tools import dev_apps

def test_window_list():
    wins = app_inventory.window_list()
    assert isinstance(wins, list)
    if wins:
        w = wins[0]
        assert "hwnd" in w
        assert "pid" in w
        assert "title" in w
        assert "process" in w
        assert "state" in w
        assert "active" in w

def test_window_snap_invalid():
    with pytest.raises(app_inventory.AppError) as exc:
        app_inventory.window_snap(999999999, "invalid_pos")
    assert "no_window" in exc.value.code or "bad_args" in exc.value.code

def test_recent_projects():
    projs = dev_apps.recent_projects()
    assert isinstance(projs, list)
    for p in projs:
        assert "ide" in p
        assert "path" in p
        assert "name" in p
        assert Path(p["path"]).exists()

def test_open_ide_file_invalid():
    res = dev_apps.open_ide_file("vscode", "Z:\\nonexistent_file_12345.xyz")
    assert not res["ok"]
    assert res["code"] == "no_file"

def test_open_ide_folder_invalid():
    res = dev_apps.open_ide_folder("vscode", "Z:\\nonexistent_folder_12345")
    assert not res["ok"]
    assert res["code"] == "bad_folder"
