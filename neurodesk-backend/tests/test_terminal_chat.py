"""Terminals, software installs and services from the chat. The PC is played by the test (it answers each step with
the agent's JSON); the agent's own sessions run for real in neurodesk_agent/tests/test_terminal.py."""
import json

import pytest

from app.database.models import Command
from app.security import permission_service

PS = {"session_id": "s1", "type": "powershell", "name": "Windows PowerShell", "pid": 11, "cwd": "C:\\Users\\me"}
CMD = {"session_id": "s2", "type": "cmd", "name": "Command Prompt", "pid": 12, "cwd": "F:\\Fyp"}
ANYDESK = {"id": "AnyDesk.AnyDesk", "name": "AnyDesk", "version": "9.8.1", "publisher": "AnyDesk Software GmbH", "installer_url": "https://download.anydesk.com/AnyDesk.exe",
           "installer_host": "download.anydesk.com", "installer_https": True, "installer_from_vendor_domain": True, "vendor_domains": ["anydesk.com"],
           "installer_sha256": "dbcb", "remote_access": True, "license": "Proprietary"}


@pytest.fixture(autouse=True)
def allow(db, user):
    permission_service.set_mode(db, user.id, "terminal", "always_allow")


class Chat:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]

    def say(self, text):
        r = self.client.post(f"/conversations/{self.conv}/messages", json={"content": text, "device_id": self.device.id}, headers=self.auth)
        assert r.status_code == 200, r.text

    def tasks(self):
        self.db.expire_all()
        return [c for c in self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id).all()
                if '"agent_type": "terminal_op"' in (c.execution_plan or "")]

    def plan(self):
        return json.loads(self.tasks()[-1].execution_plan)

    def pc(self, result, ok=True):
        task = self.tasks()[-1]
        r = self.client.put(f"/commands/{task.id}/status", json={"status": "completed" if ok else "failed", "output": json.dumps({"ok": ok, **result})},
                            headers=self.auth)
        assert r.status_code == 200, r.text

    def msgs(self):
        m = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [x for x in m if x["role"] == "assistant"]

    def last(self):
        return self.msgs()[-1]["content"]


@pytest.fixture()
def chat(client, auth, db, device):
    return Chat(client, auth, db, device)


def run_result(cmd, out="", err="", code=0, sid="s1", cwd="C:\\Users\\me", state=None):
    return {"session_id": sid, "command": cmd, "stdout": out, "stderr": err, "exit_code": code, "state": state or ("completed" if code == 0 else "failed"),
            "cwd": cwd, "duration_s": 0.4}


def test_discover_reports_only_what_exists(chat):
    chat.say("show all available terminals")
    assert chat.plan()["op"] == "discover"
    chat.pc({"terminals": [{"type": "powershell", "name": "Windows PowerShell", "installed": True, "exe": "C:\\...\\powershell.exe", "version": "5.1"},
                           {"type": "pwsh", "name": "PowerShell 7", "installed": False},
                           {"type": "vscode", "name": "VS Code integrated terminal", "supported": False, "limitation": "cannot be observed"}],
             "agent_elevated": False})
    t = chat.last()
    assert "PowerShell 7: not installed" in t and "VS Code integrated terminal: not supported" in t and "without administrator rights" in t


def test_two_sessions_stay_separate(chat):
    chat.say("open PowerShell")
    assert chat.plan()["op"] == "create" and chat.plan()["args"] == {"type": "powershell"}
    chat.pc(PS)
    assert "Opened **terminal 1**" in chat.last()
    chat.say("open cmd in F:\\Fyp")
    assert chat.plan()["args"] == {"type": "cmd", "cwd": "F:\\Fyp"}
    chat.pc(CMD)
    chat.say("run `cd` in terminal 2")
    assert chat.plan()["op"] == "execute" and chat.plan()["args"]["session_id"] == "s2"
    chat.pc(run_result("cd", "F:\\Fyp", sid="s2", cwd="F:\\Fyp"))
    chat.say("run `Get-Location` in terminal 1")
    assert chat.plan()["args"]["session_id"] == "s1"
    chat.say("switch to terminal 2")
    chat.say("run dir")
    assert chat.plan()["args"]["session_id"] == "s2"  # the selected one, never another
    chat.say("close terminal 2")
    assert chat.plan()["op"] == "close" and chat.plan()["args"] == {"session_id": "s2"}
    chat.pc({"closed": "s2", "confirmed": True, "others": ["s1"]})
    assert "Closed terminal 2 (checked" in chat.last() and "1 other session(s) still open" in chat.last()
    chat.say("run whoami")
    assert chat.plan()["args"]["session_id"] == "s1"


def test_low_risk_runs_and_reports_real_output(chat):
    chat.say("run `ipconfig`")
    p = chat.plan()
    assert p["op"] == "run_once" and p["action"] == "read" and p["args"]["command"] == "ipconfig"  # no admin, no session needed
    chat.pc(run_result("ipconfig", "Windows IP Configuration\nIPv4 Address: 192.168.1.5", sid=None))
    t = chat.last()
    assert "✓ Finished" in t and "exit code 0" in t and "192.168.1.5" in t


def test_failed_command_shows_stderr_and_exit_code(chat):
    chat.say("run nonexistentcmd123 in cmd")
    chat.pc(run_result("nonexistentcmd123", err="'nonexistentcmd123' is not recognized", code=9009, sid=None))
    assert "✗ Failed" in chat.last() and "9009" in chat.last() and "not recognized" in chat.last()


def test_high_risk_needs_yes_even_with_always_allow(chat):
    chat.say("run `Stop-Service Spooler`")
    assert "high risk" in chat.last() and "changes a Windows service" in chat.last()
    n = len(chat.tasks())
    chat.say("run `git status`")  # another command: the question is no longer the latest
    assert len(chat.tasks()) == n + 1
    chat.say("run `Remove-Item C:\\tmp\\old -Recurse`")
    chat.say("yes, run it")
    p = chat.plan()
    assert p["args"]["command"] == "Remove-Item C:\\tmp\\old -Recurse" and p["chained_from_allowed"]


def test_no_cancels_and_blocked_is_refused(chat):
    chat.say("run `format d:`")
    assert "critical risk" in chat.last()
    n = len(chat.tasks())
    chat.say("no")
    assert "not run" in chat.last() and len(chat.tasks()) == n
    chat.say("run `Set-MpPreference -DisableRealtimeMonitoring $true`")
    assert "will not run that" in chat.last() and len(chat.tasks()) == n


def test_administrator_command_goes_through_uac(chat):
    chat.say("run `Get-Service` as administrator")
    t = chat.last()
    assert "UAC prompt on the PC" in t and "cannot be approved from the phone" in t
    chat.say("yes, run it")
    p = chat.plan()
    assert p["op"] == "elevated" and p["action"] == "elevate" and p["args"]["command"] == "Get-Service"
    chat.pc({"code": "elevation_denied", "error": "The Windows administrator prompt (UAC) was declined or cancelled, so the command was NOT run."}, ok=False)
    assert "**Not run.**" in chat.last()
    chat.say("run `whoami /groups` as administrator")
    chat.say("yes")
    chat.pc({"elevated_verified": True, "exit_code": 0, "stdout": "Mandatory Label\\High Mandatory Level", "duration_s": 2})
    assert "Administrator rights were checked in that process" in chat.last()


def test_cancel_and_waiting_for_input(chat):
    chat.say("open powershell")
    chat.pc(PS)
    chat.say("run `ping -n 100 127.0.0.1`")
    chat.pc(run_result("ping", "Pinging 127.0.0.1", state="running", code=None))
    assert "Still running" in chat.last()
    chat.say("stop the running command")
    assert chat.plan()["op"] == "cancel" and chat.plan()["args"] == {"session_id": "s1"}
    chat.pc({"confirmed": True, "stopped": [{"pid": 77, "name": "PING.EXE"}], "session_closed": False})
    assert "ended PING.EXE (77)" in chat.last()
    chat.say("run `Remove-Item x -Confirm`")
    chat.pc(run_result("Remove-Item x -Confirm", "Are you sure you want to perform this action? [Y] Yes [N] No:", state="waiting_for_input", code=None))
    assert "Waiting for input" in chat.last()
    chat.say("answer N")
    assert chat.plan()["op"] == "input" and chat.plan()["args"] == {"session_id": "s1", "text": "N"}


def test_version_check(chat):
    chat.say("check my python and git versions")
    p = chat.plan()
    assert p["op"] == "run_once" and p["purpose"]["tools"] == ["python", "git"] and p["action"] == "read"
    chat.pc(run_result("…", "python|Python was not found; run without arguments to install from the Microsoft Store, or disable this shortcut|C:\\...\\WindowsApps\\python.exe\n"
                            "git|git version 2.55.0.windows.3|C:\\Program Files\\Git\\cmd\\git.exe", sid=None))
    t = chat.last()
    assert "git version 2.55.0" in t and "only the Microsoft Store shortcut" in t


def test_install_anydesk_shows_source_and_verifies(chat):
    chat.say("install AnyDesk on my PC")
    p = chat.plan()
    assert p["op"] == "sw_find" and p["args"] == {"name": "AnyDesk"}
    chat.pc({"candidates": [ANYDESK], "exact": True})
    t = chat.last()
    assert "AnyDesk.AnyDesk" in t and "download.anydesk.com" in t and "remote-access" in t and "UAC prompt on the PC" in t
    assert "yes, install it" in t
    chat.say("yes, install it")
    p = chat.plan()
    assert p["op"] == "sw_install" and p["args"] == {"id": "AnyDesk.AnyDesk"} and p["action"] == "install"
    chat.pc({"status": "installed_verified", "package": ANYDESK, "exit_code": 0, "exit_code_hex": "0x00000000",
             "verification": {"installed": True, "winget": {"id": "AnyDesk.AnyDesk", "version": "9.8.1"},
                              "apps": [{"name": "AnyDesk", "version": "9.8.1", "install_location": "C:\\Program Files (x86)\\AnyDesk"}]}})
    t = chat.last()
    assert "Installed and verified" in t and "9.8.1" in t and "C:\\Program Files (x86)\\AnyDesk" in t and "✓" in t


def test_failed_install_is_reported_not_retried(chat):
    chat.say("install anydesk")
    chat.pc({"candidates": [ANYDESK], "exact": True})
    chat.say("yes")
    chat.pc({"status": "failed", "package": ANYDESK, "exit_code": -1978335212, "exit_code_hex": "0x8A150014", "code": "install_failed",
             "error": "No internet connection, or the download server could not be reached.", "verification": {"installed": False},
             "output_tail": "Downloading https://download.anydesk.com/AnyDesk.exe\nAn unexpected error occurred"}, ok=False)
    t = chat.last()
    assert "Installation failed" in t and "No internet" in t and "Nothing was retried automatically" in t
    n = len(chat.tasks())
    chat.say("yes")
    assert len(chat.tasks()) == n  # the old confirmation was used up


def test_several_packages_offer_a_choice(chat):
    chat.say("install obs studio")
    chat.pc({"candidates": [{"name": "OBS Studio", "id": "OBSProject.OBSStudio", "version": "31"},
                            {"name": "OBS Studio Beta", "id": "OBSProject.OBSStudio.Pre-release", "version": "32"}], "exact": False})
    assert "Which one?" in chat.last()
    chat.say("1")
    assert chat.plan()["op"] == "sw_details" and chat.plan()["args"] == {"id": "OBSProject.OBSStudio"}


def test_flutter_points_to_official_instructions(chat):
    chat.say("install flutter")
    chat.pc({"candidates": [], "official_instructions": "https://docs.flutter.dev/get-started/install/windows",
             "message": "flutter is not in the Windows Package Manager; its official installation instructions are at https://docs.flutter.dev/get-started/install/windows."})
    assert "docs.flutter.dev" in chat.last() and "doesn't install it automatically" in chat.last()


def test_project_dependencies_are_inspected_then_proposed(chat):
    chat.say("install the dependencies in F:\\Fyp\\neurodesk_agent")
    p = chat.plan()
    assert p["op"] == "run_once" and p["args"]["cwd"] == "F:\\Fyp\\neurodesk_agent" and p["action"] == "read"
    chat.pc(run_result("…", json.dumps({"pubspec.yaml": False, "requirements.txt": True, "package.json": False, ".venv": True, "python": True}), sid=None))
    t = chat.last()
    assert "-m pip install -r requirements.txt" in t and ".venv" in t and "yes, run it" in t
    chat.say("yes, run it")
    p = chat.plan()
    assert p["args"]["cwd"] == "F:\\Fyp\\neurodesk_agent" and "pip install -r requirements.txt" in p["args"]["command"]


def test_service_restart_warns_for_core_services(chat):
    chat.say("restart the Dnscache service")
    assert chat.plan()["op"] == "svc_status"
    chat.pc({"services": [{"Name": "Dnscache", "DisplayName": "DNS Client", "State": "Running", "StartMode": "Auto", "critical": True}]})
    t = chat.last()
    assert "core Windows service" in t and "UAC prompt" in t
    chat.say("yes, restart it")
    p = chat.plan()
    assert p["op"] == "svc_action" and p["args"] == {"name": "Dnscache", "action": "restart"} and p["action"] == "service"
    chat.pc({"service": "Dnscache", "state": "Running", "verified": True})
    assert "now **Running** (checked)" in chat.last()
