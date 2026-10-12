"""Terminal sessions, commands, cancellation and software / service lookups — run for real on this Windows PC
(real PowerShell and cmd processes). Installing software and UAC prompts are not exercised here (they change the PC
or need a person at it); their parsing and decisions are tested on recorded winget output."""
import os
import time

import pytest
from fastapi.testclient import TestClient

from agent.main import app
from agent.services import software as sw
from agent.services import terminal as t

pytestmark = pytest.mark.skipif(os.name != "nt", reason="Windows only")


@pytest.fixture()
def sessions():
    made = []

    def make(kind, cwd=None):
        s = t.create_session(kind, cwd)
        made.append(s["session_id"])
        return s["session_id"]
    yield make
    for sid in made:
        try:
            t.close_session(sid)
        except t.TerminalError:
            pass


def test_discovery_reports_real_shells():
    d = t.discover()
    by = {x["type"]: x for x in d["terminals"]}
    assert by["powershell"]["installed"] and by["powershell"]["version"].startswith("5.")
    assert by["cmd"]["installed"] and "Windows" in by["cmd"]["version"]
    assert by["pwsh"]["installed"] == bool(t._pwsh_path())  # only when really there
    assert by["vscode"]["supported"] is False


def test_sessions_keep_their_own_directory(sessions, tmp_path):
    a = sessions("powershell", str(tmp_path))
    b = sessions("cmd", os.environ["SystemRoot"])
    (tmp_path / "sub").mkdir()
    r = t.execute(a, "cd sub; (Get-Location).Path", wait=30)
    assert r["state"] == "completed" and r["stdout"].strip().endswith("sub") and r["cwd"].endswith("sub")
    r = t.execute(b, "cd", wait=30)
    assert r["stdout"].strip().lower() == os.environ["SystemRoot"].lower()  # untouched by the other session
    r = t.execute(a, "$x = 41; $x + 1", wait=30)
    assert r["stdout"].strip() == "42"
    assert t.execute(a, "$x", wait=30)["stdout"].strip() == "41"  # variables stay in the session


def test_stdout_stderr_and_exit_codes(sessions):
    a = sessions("powershell")
    r = t.execute(a, "Write-Output ok; Write-Error boom; cmd /c exit 3", wait=30)
    assert r["stdout"].strip() == "ok" and r["stderr"].strip() == "boom" and r["exit_code"] == 3 and r["state"] == "failed"
    assert "ScriptBlock" not in r["stderr"]  # NeuroDesk's wrapper is not shown
    c = sessions("cmd")
    r = t.execute(c, "nonexistentcmd123", wait=30)
    assert r["exit_code"] == 9009 and "not recognized" in r["stderr"]
    r = t.execute(c, "echo hello & ver", wait=30)
    assert r["exit_code"] == 0 and r["stdout"].startswith("hello")


def test_cancel_stops_only_the_command(sessions):
    a = sessions("powershell")
    other = sessions("powershell")
    t.execute(other, "$keep = 'still here'", wait=20)
    r = t.execute(a, "ping -n 60 127.0.0.1", wait=2)
    assert r["state"] == "running"
    with pytest.raises(t.TerminalError) as e:
        t.execute(a, "dir", wait=1)
    assert e.value.code == "busy"  # never mixed into the running one
    c = t.cancel(a)
    assert c["confirmed"] and any(p["name"].lower() == "ping.exe" for p in c["stopped"]) and not c["session_closed"]
    assert t.output(a)["state"] == "cancelled"
    assert t.execute(a, "'alive'", wait=20)["stdout"].strip() == "alive"
    assert t.execute(other, "$keep", wait=20)["stdout"].strip() == "still here"


def test_timeout_and_close(sessions):
    a = sessions("powershell")
    r = t.execute(a, "Start-Sleep 30", timeout=5, wait=20)
    assert r["state"] == "timed_out" and r["timed_out"]
    b = sessions("cmd")
    out = t.close_session(b)
    assert out["confirmed"] and b not in [s["session_id"] for s in t.list_sessions()["sessions"]]
    with pytest.raises(t.TerminalError):
        t.execute(b, "dir")


def test_waiting_for_input_and_answer(sessions):
    c = sessions("cmd")
    r = t.execute(c, "set /p ANSWER=Your name? ", wait=8)
    assert r["state"] == "waiting_for_input"
    t.send_input(c, "zain")
    time.sleep(1.5)
    assert t.output(c)["state"] == "completed"
    assert t.execute(c, "echo %ANSWER%", wait=10)["stdout"].strip() == "zain"


def test_run_once_closes_its_session():
    before = len(t.list_sessions()["sessions"])
    r = t.run_once("powershell", "git --version", timeout=60)
    assert r["exit_code"] == 0 and r["stdout"].startswith("git version")
    assert len(t.list_sessions()["sessions"]) == before


def test_bad_inputs():
    with pytest.raises(t.TerminalError):
        t.create_session("bash")
    with pytest.raises(t.TerminalError):
        t.create_session("powershell", "Z:\\does\\not\\exist")
    with pytest.raises(t.TerminalError):
        t.run_elevated("bash", "dir")


SHOW = """Found AnyDesk [AnyDesk.AnyDesk]
Version: 9.8.1
Publisher: AnyDesk Software GmbH
License: Proprietary
Release Notes Url: https://download.anydesk.com/changelog.txt
Purchase Url: https://anydesk.com/pricing/teams
Tags:
  remote-desktop
Installer:
  Installer Type: exe
  Installer Url: https://download.anydesk.com/AnyDesk.exe
  Installer SHA256: dbcb74f0523a2e281c8e0f89cb47234ce46249ad67126dc4ea5af22d4b99af34
"""
TABLE = """Name             Id                                 Version Source
-------------------------------------------------------------------
OBS Studio       OBSProject.OBSStudio               31.0.0  winget
OBS Studio Beta  OBSProject.OBSStudio.Pre-release   32.0.0  winget
"""


def test_winget_output_parsing():
    info = sw.parse_show(SHOW)
    assert info["id"] == "AnyDesk.AnyDesk" and info["publisher"] == "AnyDesk Software GmbH"
    assert info["installer_url"] == "https://download.anydesk.com/AnyDesk.exe" and info["installer_sha256"].startswith("dbcb")
    rows = sw.parse_table(TABLE)
    assert [r["id"] for r in rows] == ["OBSProject.OBSStudio", "OBSProject.OBSStudio.Pre-release"] and rows[0]["version"] == "31.0.0"


def test_package_details_checks_source(monkeypatch):
    monkeypatch.setattr(sw, "_winget", lambda args, timeout=120: (0, SHOW))
    d = sw.details("AnyDesk.AnyDesk")
    assert d["installer_https"] and d["installer_from_vendor_domain"] and d["remote_access"] and d["vendor_domains"] == ["anydesk.com"]
    bad = SHOW.replace("https://download.anydesk.com/AnyDesk.exe", "http://mirror.example.net/AnyDesk.exe")
    monkeypatch.setattr(sw, "_winget", lambda args, timeout=120: (0, bad))
    d = sw.details("AnyDesk.AnyDesk")
    assert not d["installer_https"] and not d["installer_from_vendor_domain"]
    with pytest.raises(sw.SoftwareError) as e:
        sw.install("AnyDesk.AnyDesk")
    assert e.value.code == "untrusted_source"
    with pytest.raises(sw.SoftwareError):
        sw.details("x; Remove-Item C:\\ -Recurse")


def test_install_reports_already_installed_and_failure_honestly(monkeypatch):
    monkeypatch.setattr(sw, "_winget", lambda args, timeout=120: (0, SHOW))
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"ok": True, "installed": True, "winget": {"version": "9.8.1"}, "apps": []})
    assert sw.install("AnyDesk.AnyDesk")["status"] == "already_installed"
    state = {"n": 0}

    def check(pkg=None, name=None):
        state["n"] += 1
        return {"ok": True, "installed": False, "winget": None, "apps": []}
    monkeypatch.setattr(sw, "check_installed", check)
    monkeypatch.setattr(sw.terminal, "run_once", lambda *a, **k: {"exit_code": -1978335212, "stdout": "An unexpected error occurred: no internet", "stderr": "", "state": "failed"})
    r = sw.install("AnyDesk.AnyDesk")
    assert r["status"] == "failed" and not r["ok"] and "internet" in r["error"].lower() and state["n"] == 2  # checked before and after


def test_real_lookups_on_this_pc():
    if not sw.winget_path():
        pytest.skip("winget not installed")
    assert sw.check_installed("Git.Git")["installed"] in (True, False)
    st = sw.service_status("Spooler")
    assert st["ok"] and st["services"][0]["Name"] == "Spooler"
    assert not sw.service_status("NoSuchServiceNeuroDesk")["ok"]
    with pytest.raises(sw.SoftwareError):
        sw.service_status("x'; Stop-Service *")


def test_endpoint_refuses_unknown_ops():
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    assert client.post("/terminal/op", json={"op": "eval_python", "args": {}}).status_code == 400
    r = client.post("/terminal/op", json={"op": "execute", "args": {"session_id": "nope", "command": "dir"}}).json()
    assert r["code"] == "no_session"
