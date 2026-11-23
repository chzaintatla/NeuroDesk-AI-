"""Phase 10 tools in the registry: every window / IDE step becomes an agent step with the arguments the agent needs,
at the risk level the plan asks for, and its result is told in the chat."""

import pytest

from app.services import app_chat
from app.tools import registry
from app.tools.registry import ToolError

CTX = {}
B = chr(92)
PROJ = "F:" + B + "proj"
FILE = PROJ + B + "a.py"


def plan(name, args):
    return registry.build(name, args, CTX)[1]


def test_every_phase_10_tool_is_an_agent_step_with_args():
    cases = {
        "window.list": {},
        "window.focus": {"name": "VS Code"},
        "window.minimize": {"name": "chrome"},
        "window.maximize": {"name": "notepad"},
        "window.restore": {"name": "notepad"},
        "window.close": {"name": "notepad"},
        "window.snap": {"name": "notepad", "position": "left"},
        "app.kill": {"name": "notepad"},
        "ide.open": {"ide": "cursor", "path": PROJ},
        "cursor.open": {"path": PROJ},
        "antigravity.open": {"path": PROJ},
        "ide.open_file": {"ide": "vscode", "path": FILE, "line": "12"},
        "ide.recent_projects": {},
        "ide.new_terminal": {"ide": "vscode"},
        "ide.save_all": {"ide": "cursor"},
        "ide.close_folder": {"ide": "cursor"},
        "ide.send_task": {"ide": "cursor", "folder": PROJ, "task": "add tests"},
        "app.ui_tree": {"hwnd": 5},
        "app.ui_act": {"hwnd": 5, "element": 3, "action": "type", "text": "hi"},
    }
    for name, args in cases.items():
        p = plan(name, args)
        assert p["agent_type"] == "app_op" and p["op"] and isinstance(p["args"], dict), name
        assert not p.get("powershell_command"), name  # nothing is run as a script


def test_args_the_agent_reads():
    snap = plan("window.snap", {"name": "notepad", "position": "right"})["args"]
    assert snap["name"].lower() == "notepad" and snap["action"] == "snap:right"
    focus = plan("window.focus", {"name": "VS Code"})["args"]
    assert focus["name"] and focus["action"] == "focus"
    assert plan("ide.open", {"ide": "VS Code", "path": PROJ})["args"] == {"ide": "vscode", "path": PROJ}
    assert plan("ide.open_file", {"ide": "cursor", "path": FILE, "line": "7"})["args"]["line"] == 7
    t = plan("ide.send_task", {"ide": "cursor", "folder": PROJ, "task": "add tests"})
    assert t["op"] == "ide_task" and t["args"] == {"ide": "cursor", "folder": PROJ, "prompt": "add tests"}
    assert plan("ide.recent_projects", {"ide": "cursor"})["args"] == {"ide": "cursor"}
    assert plan("ide.save_all", {"ide": "cursor"})["args"] == {"ide": "cursor", "command": "save_all"}


def test_risk_levels():
    risk = {
        n: plan(n, a)["registry_risk"]
        for n, a in {
            "window.focus": {"name": "x"},
            "window.snap": {"name": "x", "position": "left"},
            "window.close": {"name": "x"},
            "app.kill": {"name": "x"},
            "ide.send_task": {"ide": "cursor", "folder": "F:" + B + "p", "task": "t"},
            "ide.open": {"ide": "cursor", "path": "F:" + B + "p"},
            "app.ui_act": {"hwnd": 1, "element": 1, "action": "click"},
        }.items()
    }
    assert risk["window.focus"] == "safe" and risk["window.snap"] == "safe" and risk["ide.open"] == "safe"
    assert (
        risk["window.close"] == "sensitive"
        and risk["ide.send_task"] == "sensitive"
        and risk["app.ui_act"] == "sensitive"
    )
    assert risk["app.kill"] == "dangerous"
    assert plan("app.kill", {"name": "x"})["requires_confirmation"] is True


def test_bad_arguments_are_refused():
    for name, args in (
        ("window.snap", {"name": "x", "position": "middle"}),
        ("ide.open", {"ide": "notepad", "path": "F:" + B + "p"}),
        ("app.ui_act", {"hwnd": 1, "element": 1, "action": "drag"}),
        ("app.ui_act", {"hwnd": 1, "element": 1, "action": "type"}),
    ):
        with pytest.raises(ToolError):
            registry.build(name, args, CTX)
    with pytest.raises(ToolError):
        registry.build("window.focus", {}, CTX)


def test_no_duplicate_tool_names():
    names = [t.name for t in registry._T]
    assert len(names) == len(set(names))


def test_chat_replies():
    f = app_chat._desktop_text
    assert (
        "brought to the front (checked)"
        in f("window_op", {"args": {"action": "focus"}}, {"verified": True, "windows": [{"title": "repo - Code"}]})[0]
    )
    assert (
        "snapped right"
        in f("window_op", {"args": {"action": "snap:right"}}, {"verified": True, "windows": [{"title": "n"}]})[0]
    )
    assert (
        "did not change"
        in f("window_op", {"args": {"action": "maximize"}}, {"verified": False, "windows": [{"title": "n"}]})[0]
    )
    assert (
        "2 more window(s)"
        in f(
            "window_op",
            {"args": {"action": "close"}},
            {"verified": True, "windows": [{"title": "n"}], "other_windows": 2},
        )[0]
    )
    assert "Ended notepad" in f("app_kill", {"args": {}}, {"verified": True, "name": "notepad", "ended": [1]})[0]
    assert "chat command" in f("ide_task", {"args": {"ide": "antigravity"}}, {"route": "cli", "ide": "antigravity"})[0]
    assert "chat panel" in f("ide_task", {"args": {"ide": "cursor"}}, {"route": "ui", "ide": "cursor", "note": "n"})[0]
    assert f("recent_projects", {}, {"projects": []})[0].startswith("No recent projects")
    assert f("unknown_op", {}, {}) == ("", "")
