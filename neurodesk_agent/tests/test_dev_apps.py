"""AI coding apps: folder checks, supported command lines only, the MCP approval server, and the approval relay."""
import json
import subprocess
import sys
from pathlib import Path
from unittest import mock

import pytest
from fastapi.testclient import TestClient

from agent import mcp_approve
from agent.main import app, _dev_runs
from agent.tools import dev_apps


def test_folder_checks(tmp_path):
    assert dev_apps.check_folder(str(tmp_path)) == tmp_path.resolve()
    for bad in (r"relative\path", str(tmp_path / "missing"), r"C:\Windows", "C:\\"):
        with pytest.raises(ValueError):
            dev_apps.check_folder(bad)


def test_antigravity_prompt_uses_its_chat_command(tmp_path, monkeypatch):
    monkeypatch.setattr(dev_apps, "_antigravity", lambda: {"installed": True, "exe": "AG.exe", "cli": "cli.js", "process": "Antigravity IDE"})
    monkeypatch.setattr(dev_apps, "_claude_desktop_app_id", lambda: None)
    monkeypatch.setattr(dev_apps, "_claude_code_cli", lambda: None)
    monkeypatch.setattr(dev_apps, "window_titles", lambda p: [f"{tmp_path.name} - Antigravity IDE"])
    calls = []
    monkeypatch.setattr(dev_apps.subprocess, "run", lambda args, **k: calls.append((args, k)) or mock.Mock(returncode=0, stdout="", stderr=""))
    r = dev_apps.antigravity_prompt(str(tmp_path), 'build a login page"; rm -rf /')
    assert r["ok"] and r["window_verified"]
    args, kw = calls[0]
    assert args == ["AG.exe", "cli.js", "chat", "-m", "agent", "-r", 'build a login page"; rm -rf /']  # one argument, no shell
    assert kw["cwd"] == str(tmp_path.resolve()) and kw["env"]["ELECTRON_RUN_AS_NODE"] == "1"


def test_claude_desktop_cannot_open_folders_without_cli(tmp_path, monkeypatch):
    monkeypatch.setattr(dev_apps, "_claude_code_cli", lambda: None)
    monkeypatch.setattr(dev_apps, "_claude_desktop_app_id", lambda: "Claude_x!Claude")
    monkeypatch.setattr(dev_apps, "window_titles", lambda p: [])
    r = dev_apps.open_folder("claude_desktop", str(tmp_path))
    assert r["ok"] is False and r["code"] == "unsupported" and "claude --desktop" in r["error"]


def test_changes_since(tmp_path):
    import time
    (tmp_path / "old.txt").write_text("a")
    since = time.time() + 0.5
    time.sleep(1)
    (tmp_path / "src").mkdir()
    (tmp_path / "src" / "login.tsx").write_text("b")
    assert dev_apps.changes_since(tmp_path, since) == [str(Path("src") / "login.tsx")]


def test_claude_code_run_streams_and_returns_result(tmp_path, monkeypatch):
    fake = tmp_path / "fake_claude.py"
    fake.write_text(
        "import json,sys,os\n"
        "assert '--permission-prompt-tool' in sys.argv and 'mcp__neurodesk__approve' in sys.argv\n"
        "open('made.txt','w').write('x')\n"
        "print(json.dumps({'type':'system','subtype':'init','session_id':'s1'}))\n"
        "print(json.dumps({'type':'assistant','message':{'content':[{'type':'tool_use','name':'Write','input':{'file_path':'made.txt'}}]}}))\n"
        "print(json.dumps({'type':'result','is_error':False,'result':'Built the page.','session_id':'s1','total_cost_usd':0.12,'num_turns':3}))\n")
    cmd = tmp_path / "claude.cmd"
    cmd.write_text(f'@"{sys.executable}" "{fake}" %*\n')
    monkeypatch.setattr(dev_apps, "_claude_code_cli", lambda: str(cmd))
    project = tmp_path / "proj"
    project.mkdir()
    progress = []
    r = dev_apps.claude_code_run(str(project), "build it", "run1", None, progress.append, ["python", "-m", "agent.mcp_approve"])
    assert r["ok"] and r["result"] == "Built the page." and r["session_id"] == "s1" and r["cost_usd"] == 0.12
    assert progress == ["Claude Code: Write made.txt"] and r["changed_files"] == ["made.txt"]


def test_mcp_server_protocol(monkeypatch):
    assert mcp_approve.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}})["result"]["protocolVersion"] == "2025-06-18"
    assert mcp_approve.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}) is None
    assert mcp_approve.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})["result"]["tools"][0]["name"] == "approve"
    monkeypatch.setattr(mcp_approve.requests, "post", lambda *a, **k: mock.Mock(status_code=200, json=lambda: {"allow": True}))
    out = mcp_approve.handle({"jsonrpc": "2.0", "id": 3, "method": "tools/call",
                              "params": {"name": "approve", "arguments": {"tool_name": "Bash", "input": {"command": "npm test"}}}})
    assert json.loads(out["result"]["content"][0]["text"]) == {"behavior": "allow", "updatedInput": {"command": "npm test"}}
    monkeypatch.setattr(mcp_approve.requests, "post", mock.Mock(side_effect=mcp_approve.requests.ConnectionError()))
    out = mcp_approve.handle({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "approve", "arguments": {"tool_name": "Bash"}}})
    assert json.loads(out["result"]["content"][0]["text"])["behavior"] == "deny"  # anything wrong is a deny


def test_mcp_server_over_stdio():
    p = subprocess.run([sys.executable, "-m", "agent.mcp_approve"], input=json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}) + "\n",
                       capture_output=True, text=True, timeout=30, cwd=str(Path(__file__).parent.parent))
    assert json.loads(p.stdout.splitlines()[0])["result"]["tools"][0]["name"] == "approve"


def test_approval_relay(monkeypatch):
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    _dev_runs["r1"] = {"backend": "https://srv", "token": "t", "command_id": 7}
    seen = []

    def fake(method, url, json=None, timeout=None, headers=None):
        seen.append((method, url, json))
        if url.endswith("/external-permission"):
            return mock.Mock(status_code=200, json=lambda: {"request_id": 42})
        return mock.Mock(status_code=200, json=lambda: {"status": "denied"})
    monkeypatch.setattr("agent.main.requests.request", fake)
    r = client.post("/dev/approval", json={"run_id": "r1", "tool_name": "Bash", "input": {"command": "rm -rf build"}}).json()
    assert r["allow"] is False and "denied" in r["message"]
    assert seen[0][1] == "https://srv/commands/7/external-permission" and seen[0][2]["action"] == "Bash"
    assert client.post("/dev/approval", json={"run_id": "nope", "tool_name": "Bash"}).json()["allow"] is False
    _dev_runs.clear()


def test_project_changes_looks_for_the_window_of_the_right_ide(tmp_path, monkeypatch):
    from agent.tools import dev_apps
    seen = []
    monkeypatch.setattr(dev_apps, "window_titles", lambda proc: seen.append(proc) or (["proj - Cursor"] if proc == "Cursor" else []))
    monkeypatch.setattr(dev_apps, "check_folder", lambda f: tmp_path)
    (tmp_path / "a.txt").write_text("x")
    r = dev_apps.project_changes(str(tmp_path), 0, "cursor")
    assert r["ok"] and r["running"] is True and r["app"] == "cursor" and "a.txt" in r["changed_files"]
    assert dev_apps.project_changes(str(tmp_path), 0, "vscode")["running"] is False
    assert dev_apps.project_changes(str(tmp_path), 0)["app"] == "antigravity"           # the old call keeps working
    assert seen == ["Cursor", "Code", "Antigravity IDE"]
