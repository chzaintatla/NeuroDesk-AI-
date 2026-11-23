"""Terminals, software installs and services from the chat. The PC is played by the test (it answers each step with
the agent's JSON); the agent's own sessions run for real in neurodesk_agent/tests/test_terminal.py."""

import json

import pytest

from app.database.models import Command
from app.security import permission_service

PS = {"session_id": "s1", "type": "powershell", "name": "Windows PowerShell", "pid": 11, "cwd": "C:\\Users\\me"}
CMD = {"session_id": "s2", "type": "cmd", "name": "Command Prompt", "pid": 12, "cwd": "F:\\Fyp"}
ANYDESK = {
    "id": "AnyDesk.AnyDesk",
    "name": "AnyDesk",
    "version": "9.8.1",
    "publisher": "AnyDesk Software GmbH",
    "installer_url": "https://download.anydesk.com/AnyDesk.exe",
    "installer_host": "download.anydesk.com",
    "installer_https": True,
    "installer_from_vendor_domain": True,
    "vendor_domains": ["anydesk.com"],
    "installer_sha256": "dbcb",
    "remote_access": True,
    "license": "Proprietary",
}


@pytest.fixture(autouse=True)
def allow(db, user):
    permission_service.set_mode(db, user.id, "terminal", "always_allow")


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
            if '"agent_type": "terminal_op"' in (c.execution_plan or "")
        ]

    def plan(self):
        return json.loads(self.tasks()[-1].execution_plan)

    def pc(self, result, ok=True):
        task = self.tasks()[-1]
        r = self.client.put(
            f"/commands/{task.id}/status",
            json={"status": "completed" if ok else "failed", "output": json.dumps({"ok": ok, **result})},
            headers=self.auth,
        )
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
    return {
        "session_id": sid,
        "command": cmd,
        "stdout": out,
        "stderr": err,
        "exit_code": code,
        "state": state or ("completed" if code == 0 else "failed"),
        "cwd": cwd,
        "duration_s": 0.4,
    }


def test_discover_reports_only_what_exists(chat):
    chat.say("show all available terminals")
    assert chat.plan()["op"] == "discover"
    chat.pc(
        {
            "terminals": [
                {
                    "type": "powershell",
                    "name": "Windows PowerShell",
                    "installed": True,
                    "exe": "C:\\...\\powershell.exe",
                    "version": "5.1",
                },
                {"type": "pwsh", "name": "PowerShell 7", "installed": False},
                {
                    "type": "vscode",
                    "name": "VS Code integrated terminal",
                    "supported": False,
                    "limitation": "cannot be observed",
                },
            ],
            "agent_elevated": False,
        }
    )
    t = chat.last()
    assert (
        "PowerShell 7: not installed" in t
        and "VS Code integrated terminal: not supported" in t
        and "without administrator rights" in t
    )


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
    assert (
        p["op"] == "run_once" and p["action"] == "read" and p["args"]["command"] == "ipconfig"
    )  # no admin, no session needed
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
    chat.pc(
        {
            "code": "elevation_denied",
            "error": "The Windows administrator prompt (UAC) was declined or cancelled, so the command was NOT run.",
        },
        ok=False,
    )
    assert "**Not run.**" in chat.last()
    chat.say("run `whoami /groups` as administrator")
    chat.say("yes")
    chat.pc(
        {"elevated_verified": True, "exit_code": 0, "stdout": "Mandatory Label\\High Mandatory Level", "duration_s": 2}
    )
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
    chat.pc(
        run_result(
            "Remove-Item x -Confirm",
            "Are you sure you want to perform this action? [Y] Yes [N] No:",
            state="waiting_for_input",
            code=None,
        )
    )
    assert "Waiting for input" in chat.last()
    chat.say("answer N")
    assert chat.plan()["op"] == "input" and chat.plan()["args"] == {"session_id": "s1", "text": "N"}


def test_version_check(chat):
    chat.say("check my python and git versions")
    p = chat.plan()
    assert p["op"] == "run_once" and p["purpose"]["tools"] == ["python", "git"] and p["action"] == "read"
    chat.pc(
        run_result(
            "…",
            "python|Python was not found; run without arguments to install from the Microsoft Store, or disable this shortcut|C:\\...\\WindowsApps\\python.exe\n"
            "git|git version 2.55.0.windows.3|C:\\Program Files\\Git\\cmd\\git.exe",
            sid=None,
        )
    )
    t = chat.last()
    assert "git version 2.55.0" in t and "only the Microsoft Store shortcut" in t


def prep(pkg, version=None, **kw):
    """What the PC's sw_prepare answers for a package (the agent's software.prepare)."""
    base = {
        "ok": True,
        "curated": True,
        "package": pkg,
        "version": version or pkg.get("version"),
        "available_versions": [],
        "skipped_prereleases": [],
        "size_bytes": 8553912,
        "compatibility": {"ok": True, "blocking": [], "warnings": []},
        "profile": {
            "os": "Microsoft Windows 11 Pro",
            "build": "10.0.22631",
            "architecture": "AMD64",
            "free_disk_gb": 40.0,
            "is_admin": False,
        },
        "requires_admin": "maybe",
        "installed": False,
        "installed_version": None,
        "update_available": False,
        "official_url": None,
        "source": "winget",
    }
    base.update(kw)
    return base


def test_install_anydesk_shows_source_and_verifies(chat):
    chat.say("install AnyDesk on my PC")
    p = chat.plan()
    assert p["op"] == "sw_prepare" and p["args"] == {"name": "AnyDesk"}
    chat.pc(prep({**ANYDESK, "remote_access": True}, official_url="https://anydesk.com/en/downloads/windows"))
    t = chat.last()
    assert (
        "AnyDesk.AnyDesk" in t
        and "AnyDesk Software GmbH" in t
        and "9.8.1" in t
        and "8 MB" in t
        and "anydesk.com" in t
        and "remote-access" in t
    )
    assert (
        "Requires administrator: maybe" in t
        and "SHA-256" in t
        and "digital signature" in t
        and "Windows 11" in t
        and "40.0 GB free" in t
    )
    assert "yes, install it" in t
    chat.say("yes, install it")
    p = chat.plan()
    assert (
        p["op"] == "sw_install_verified"
        and p["args"] == {"id": "AnyDesk.AnyDesk", "version": "9.8.1", "source": "winget"}
        and p["action"] == "install"
    )
    chat.pc(
        {
            "status": "installed_verified",
            "package": ANYDESK,
            "exit_code": 0,
            "exit_code_hex": "0x00000000",
            "verification": {
                "installed": True,
                "winget": {"id": "AnyDesk.AnyDesk", "version": "9.8.1"},
                "apps": [
                    {"name": "AnyDesk", "version": "9.8.1", "install_location": "C:\\Program Files (x86)\\AnyDesk"}
                ],
            },
        }
    )
    t = chat.last()
    assert "Installed and verified" in t and "9.8.1" in t and "C:\\Program Files (x86)\\AnyDesk" in t and "✓" in t


def test_failed_install_is_reported_not_retried(chat):
    chat.say("install anydesk")
    chat.pc(prep(ANYDESK))
    chat.say("yes")
    chat.pc(
        {
            "status": "failed",
            "package": ANYDESK,
            "exit_code": -1978335212,
            "exit_code_hex": "0x8A150014",
            "code": "install_failed",
            "error": "No internet connection, or the download server could not be reached.",
            "verification": {"installed": False},
            "output_tail": "Downloading https://download.anydesk.com/AnyDesk.exe\nAn unexpected error occurred",
        },
        ok=False,
    )
    t = chat.last()
    assert "Installation failed" in t and "No internet" in t and "Nothing was retried automatically" in t
    n = len(chat.tasks())
    chat.say("yes")
    assert len(chat.tasks()) == n  # the old confirmation was used up


def test_several_packages_offer_a_choice(chat):
    chat.say("install obs studio")
    chat.pc(
        {
            "candidates": [
                {"name": "OBS Studio", "id": "OBSProject.OBSStudio", "version": "31"},
                {"name": "OBS Studio Beta", "id": "OBSProject.OBSStudio.Pre-release", "version": "32"},
            ],
            "exact": False,
        }
    )
    assert "Which one?" in chat.last()
    chat.say("1")
    assert chat.plan()["op"] == "sw_prepare" and chat.plan()["args"] == {"id": "OBSProject.OBSStudio"}


def test_flutter_points_to_official_instructions(chat):
    chat.say("install flutter")
    chat.pc(
        {
            "candidates": [],
            "official_instructions": "https://docs.flutter.dev/get-started/install/windows",
            "message": "flutter is not in the Windows Package Manager; its official installation instructions are at https://docs.flutter.dev/get-started/install/windows.",
        }
    )
    assert "docs.flutter.dev" in chat.last() and "doesn't install it automatically" in chat.last()


def test_project_dependencies_are_inspected_then_proposed(chat):
    chat.say("install the dependencies in F:\\Fyp\\neurodesk_agent")
    p = chat.plan()
    assert p["op"] == "run_once" and p["args"]["cwd"] == "F:\\Fyp\\neurodesk_agent" and p["action"] == "read"
    chat.pc(
        run_result(
            "…",
            json.dumps(
                {"pubspec.yaml": False, "requirements.txt": True, "package.json": False, ".venv": True, "python": True}
            ),
            sid=None,
        )
    )
    t = chat.last()
    assert "-m pip install -r requirements.txt" in t and ".venv" in t and "yes, run it" in t
    chat.say("yes, run it")
    p = chat.plan()
    assert p["args"]["cwd"] == "F:\\Fyp\\neurodesk_agent" and "pip install -r requirements.txt" in p["args"]["command"]


def test_service_restart_warns_for_core_services(chat):
    chat.say("restart the Dnscache service")
    assert chat.plan()["op"] == "svc_status"
    chat.pc(
        {
            "services": [
                {
                    "Name": "Dnscache",
                    "DisplayName": "DNS Client",
                    "State": "Running",
                    "StartMode": "Auto",
                    "critical": True,
                }
            ]
        }
    )
    t = chat.last()
    assert "core Windows service" in t and "UAC prompt" in t
    chat.say("yes, restart it")
    p = chat.plan()
    assert (
        p["op"] == "svc_action" and p["args"] == {"name": "Dnscache", "action": "restart"} and p["action"] == "service"
    )
    chat.pc({"service": "Dnscache", "state": "Running", "verified": True})
    assert "now **Running** (checked)" in chat.last()


VLC = {
    "id": "VideoLAN.VLC",
    "name": "VLC media player",
    "version": "3.0.21",
    "publisher": "VideoLAN",
    "installer_url": "https://get.videolan.org/vlc.exe",
    "installer_host": "get.videolan.org",
    "installer_https": True,
    "installer_from_vendor_domain": True,
    "vendor_domains": ["videolan.org"],
    "installer_sha256": "aa",
    "license": "GPL",
}
ZIP = {
    "id": "7zip.7zip",
    "name": "7-Zip",
    "version": "24",
    "publisher": "Igor Pavlov",
    "installer_url": "https://www.7-zip.org/a/7z.exe",
    "installer_host": "www.7-zip.org",
    "installer_https": True,
    "installer_from_vendor_domain": True,
    "vendor_domains": ["7-zip.org"],
    "installer_sha256": "bb",
    "license": "LGPL",
}
DONE = {
    "status": "installed_verified",
    "exit_code": 0,
    "exit_code_hex": "0x0",
    "verification": {"installed": True, "winget": {"version": "1"}, "apps": [{"name": "x"}]},
}


def test_two_programs_install_one_after_the_other(chat):
    chat.say("install vlc and 7zip")
    assert chat.plan()["args"] == {"name": "vlc"}
    chat.pc(prep(VLC, curated=False))
    chat.say("yes, install it")
    assert chat.plan()["op"] == "sw_install_verified" and chat.plan()["args"]["id"] == "VideoLAN.VLC"
    chat.pc({**DONE, "package": VLC})
    assert chat.plan()["op"] == "sw_prepare" and chat.plan()["args"] == {
        "name": "7zip"
    }  # the second one starts by itself
    chat.pc(prep(ZIP, curated=False))
    chat.say("yes, install it")
    assert chat.plan()["args"]["id"] == "7zip.7zip"


@pytest.mark.parametrize(
    "text,name",
    [
        ("I need Python installed on my laptop", "Python"),
        ("get me VLC", "VLC"),
        ("set up node js", "node js"),
        ("download and install Zoom", "Zoom"),
    ],
)
def test_natural_wording_for_install(chat, text, name):
    chat.say(text)
    assert chat.plan()["op"] == "sw_prepare" and chat.plan()["args"] == {"name": name}


def test_update_everything_lists_the_updates_then_asks_once(chat):
    chat.say("update all my software")
    assert chat.plan()["op"] == "sw_upgradable" and chat.plan()["action"] == "read"
    chat.pc(
        {
            "count": 2,
            "packages": [
                {"name": "Git", "id": "Git.Git", "version": "2.55", "available": "2.56"},
                {"name": "VLC", "id": "VideoLAN.VLC", "version": "3.0.20", "available": "3.0.21"},
            ],
        }
    )
    t = chat.last()
    assert "Update all of them" in t and "yes, update them" in t
    n = len(chat.tasks())
    chat.say("yes, update them")
    p = chat.plan()
    assert len(chat.tasks()) == n + 1 and p["op"] == "run_once" and "winget upgrade --all" in p["args"]["command"]


def test_nothing_to_update_says_so(chat):
    chat.say("update everything")
    chat.pc({"count": 0, "packages": []})
    assert "already up to date" in chat.last()


def test_planner_software_call_uses_the_checked_flow(chat, monkeypatch):
    from app.agents import tool_planner

    monkeypatch.setattr(
        tool_planner,
        "plan",
        lambda *a, **k: {
            "type": "calls",
            "calls": [{"tool": "software.install", "arguments": {"name": "Adobe Reader"}}],
        },
    )
    chat.say("kindly put adobe reader on this machine, my friend")
    p = chat.plan()
    assert p["op"] == "sw_prepare" and p["args"] == {"name": "Adobe Reader"}  # never `winget --id "Adobe Reader"`


def test_not_in_winget_points_to_the_web(chat):
    chat.say("install my special tool")
    chat.pc({"candidates": [], "exact": False, "count": 0})
    assert "not in the Windows Package Manager" in chat.last() and "official download" in chat.last()


def test_a_request_in_words_is_not_run_as_a_command(chat, monkeypatch):
    from app.agents import tool_planner

    monkeypatch.setattr(
        tool_planner, "plan", lambda *a, **k: {"type": "failed", "code": "X", "reason": "ai_unavailable"}
    )
    chat.say("run the setup.exe in downloads")
    assert not chat.tasks()  # nothing was sent to the PC as a PowerShell command


def test_without_ai_a_kill_request_never_opens_the_app(chat, monkeypatch):
    from app.agents import tool_planner

    assert tool_planner.fallback("kill chrome") is None
    assert tool_planner.fallback("force close notepad") is None
    assert tool_planner.fallback("open chrome")["calls"][0]["tool"] == "app.open"
    assert tool_planner.fallback("close notepad")["calls"][0]["tool"] == "app.close"


# ---------------------------------------------------------------- Phase 13: checks before and after an install


def test_already_installed_offers_update_instead(chat):
    chat.say("install git")
    chat.pc(
        prep(
            {**ANYDESK, "id": "Git.Git", "name": "Git", "version": "2.56.0.4"},
            installed=True,
            installed_version="2.55.0.5",
            update_available=True,
        )
    )
    t = chat.last()
    assert "already installed" in t and "2.55.0.5" in t and "2.56.0.4" in t and "update Git" in t
    n = len(chat.tasks())
    chat.say("yes")
    assert len(chat.tasks()) == n  # nothing was asked to be installed


def test_already_newest_is_just_said(chat):
    chat.say("install vlc")
    chat.pc(prep(VLC, version="3.0.21", installed=True, installed_version="3.0.21", update_available=False))
    assert "already installed and is the newest version" in chat.last()


def test_update_runs_the_verified_install_as_an_upgrade(chat):
    chat.say("update git")
    chat.pc(
        prep(
            {**ANYDESK, "id": "Git.Git", "name": "Git", "version": "2.56.0.4"},
            installed=True,
            installed_version="2.55.0.5",
            update_available=True,
        )
    )
    t = chat.last()
    assert "**Update Git**" in t and "(you have 2.55.0.5)" in t and "yes, update it" in t
    chat.say("yes, update it")
    p = chat.plan()
    assert p["op"] == "sw_install_verified" and p["args"] == {
        "id": "Git.Git",
        "version": "2.56.0.4",
        "source": "winget",
        "upgrade": True,
    }


def test_update_when_already_newest(chat):
    chat.say("update vlc")
    chat.pc(prep(VLC, version="3.0.21", installed=True, installed_version="3.0.21", update_available=False))
    assert "already the newest version" in chat.last()


def test_a_pc_that_cannot_run_it_is_told_before_any_download(chat):
    chat.say("install zoom")
    chat.pc(
        prep(
            {**ANYDESK, "id": "Zoom.Zoom", "name": "Zoom Workplace", "publisher": "Zoom"},
            compatibility={
                "ok": False,
                "blocking": ["Not enough free disk space on C:: 0.4 GB free, about 1.0 GB needed."],
                "warnings": [],
            },
        )
    )
    t = chat.last()
    assert "cannot be installed on this PC" in t and "Not enough free disk space" in t and "Nothing was downloaded" in t
    assert chat.plan()["op"] == "sw_prepare"  # no install step was made


def test_warnings_and_preview_builds_are_shown(chat):
    chat.say("install python")
    chat.pc(
        prep(
            {
                **VLC,
                "id": "Python.Python.3.13",
                "name": "Python 3.13",
                "version": "3.13.17",
                "publisher": "Python Software Foundation",
            },
            skipped_prereleases=["3.14.0-rc1", "3.14.0-beta4"],
            requires_admin="yes",
            compatibility={
                "ok": True,
                "blocking": [],
                "warnings": [
                    "This installer is for x64; Windows on ARM runs it through emulation, which can be slower."
                ],
            },
        )
    )
    t = chat.last()
    assert (
        "skipped the preview builds 3.14.0-rc1, 3.14.0-beta4" in t
        and "Requires administrator: yes" in t
        and "emulation" in t
    )


def test_an_unlisted_package_is_marked_as_unchecked_publisher(chat):
    chat.say("install some tool")
    chat.pc(prep({**VLC, "installer_from_vendor_domain": False, "installer_host": "cdn.example.net"}, curated=False))
    t = chat.last()
    assert "not one of NeuroDesk's ten checked apps" in t and "cdn.example.net" in t


def test_store_app_is_confirmed_and_installed_from_the_store(chat):
    chat.say("install whatsapp")
    chat.pc(
        prep(
            {
                "id": "9NKSQGP7F2NH",
                "name": "WhatsApp",
                "publisher": "WhatsApp Inc.",
                "version": None,
                "source": "msstore",
            },
            version=None,
            size_bytes=None,
            source="msstore",
            requires_admin="no",
            verification="The Microsoft Store signs and checks this app; there is no separate installer file to hash.",
        )
    )
    t = chat.last()
    assert (
        "Microsoft Store" in t
        and "Requires administrator: no" in t
        and "Microsoft Store signs and checks" in t
        and "Size: not stated" in t
    )
    chat.say("yes, install it")
    assert (
        chat.plan()["args"] == {"id": "9NKSQGP7F2NH", "version": None, "source": "msstore"}
        or chat.plan()["args"]["source"] == "msstore"
    )


def test_report_says_what_was_checked(chat):
    chat.say("install anydesk")
    chat.pc(prep(ANYDESK))
    chat.say("yes")
    chat.pc(
        {
            "status": "installed_verified",
            "package": ANYDESK,
            "exit_code": 0,
            "exit_code_hex": "0x0",
            "download_check": {
                "verified": True,
                "signer": "AnyDesk Software GmbH",
                "signature": "Valid",
                "hash_matches": True,
            },
            "verification": {"installed": True, "winget": {"version": "9.8.1"}, "apps": [{"name": "AnyDesk"}]},
        }
    )
    t = chat.last()
    assert "SHA-256 matched the manifest ✓" in t and "signed by AnyDesk Software GmbH" in t


def test_a_failed_check_is_reported_and_nothing_ran(chat):
    chat.say("install anydesk")
    chat.pc(prep(ANYDESK))
    chat.say("yes")
    chat.pc(
        {
            "ok": False,
            "status": "verification_failed",
            "code": "verification_failed",
            "package": ANYDESK,
            "error": "NeuroDesk did not run the installer: its checksum does not match the one in the package's manifest.",
            "verification_check": {
                "error": "NeuroDesk did not run the installer: its checksum does not match the one in the package's manifest."
            },
        },
        ok=False,
    )
    t = chat.last()
    assert "did not pass the safety check" in t and "checksum does not match" in t
    assert not [
        x for x in chat.tasks() if json.loads(x.execution_plan).get("op") == "sw_install"
    ]  # the plain install was never sent


@pytest.mark.parametrize(
    "text", ["which version of anydesk do I have", "what version of Zoom is installed", "what version is AnyDesk"]
)
def test_which_version_question(chat, text):
    chat.say(text)
    p = chat.plan()
    assert p["op"] == "sw_version" and p["action"] == "read"
    chat.pc({"installed": True, "name": "AnyDesk", "version": "9.8.1", "available": "9.8.3", "update_available": True})
    t = chat.last()
    assert "AnyDesk" in t and "9.8.1" in t and "9.8.3" in t and "update AnyDesk" in t


def test_version_when_not_installed(chat):
    chat.say("which version of anydesk do I have")
    chat.pc({"installed": False, "name": "AnyDesk"})
    assert "AnyDesk is not installed on this PC." in chat.last()


def test_uninstall_goes_through_prepare_and_confirms(chat):
    chat.say("uninstall vlc")
    assert chat.plan()["op"] == "sw_prepare"
    chat.pc(prep(VLC, curated=False, installed=True, installed_version="3.0.20"))
    assert "Uninstall VLC media player" in chat.last() and "yes, uninstall it" in chat.last()
    chat.say("yes, uninstall it")
    assert chat.plan()["op"] == "sw_uninstall" and chat.plan()["args"] == {"id": "VideoLAN.VLC"}


def test_uninstall_of_something_not_installed(chat):
    chat.say("uninstall vlc")
    chat.pc(prep(VLC, curated=False, installed=False))
    assert "is not installed, so there is nothing to uninstall" in chat.last()


def test_chocolatey_is_offered_not_run(chat):
    chat.say("install some obscure tool")
    chat.pc(
        {
            "candidates": [],
            "exact": False,
            "count": 0,
            "curated": False,
            "chocolatey": [{"id": "obscure-tool", "version": "1.2", "command": "choco install obscure-tool -y"}],
        }
    )
    t = chat.last()
    assert (
        "Chocolatey" in t
        and "community-maintained" in t
        and "choco install obscure-tool -y" in t
        and "as administrator" in t
    )
    assert chat.plan()["op"] == "sw_prepare"  # nothing was installed or queued
