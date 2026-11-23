"""Browser discovery (from each browser's own profile list) and the /browser/op relay to the extension."""
import asyncio
import json
from pathlib import Path
from unittest import mock

import pytest
from fastapi.testclient import TestClient

from agent.main import app
from agent.services import browser_discovery as bd
from agent.services import mail_bridge


@pytest.fixture()
def browsers(tmp_path, monkeypatch):
    chrome_exe = tmp_path / "chrome.exe"
    chrome_exe.write_text("")
    ff_exe = tmp_path / "firefox.exe"
    ff_exe.write_text("")
    ud = tmp_path / "Chrome User Data"
    ud.mkdir()
    (ud / "Local State").write_text(json.dumps({"profile": {"last_used": "Profile 1", "info_cache": {
        "Default": {"name": "Personal", "user_name": "me@gmail.com"},
        "Profile 1": {"name": "Work", "user_name": "me@company.com"},
        "Profile 2": {"name": "Development", "user_name": ""},
    }}}))
    ff = tmp_path / "Firefox"
    ff.mkdir()
    # as Firefox writes it: the profile it really starts with is named by [Install...]; "Default=1" sits on the old, unused one
    (ff / "profiles.ini").write_text(
        "[General]\nStartWithLastProfile=1\n\n"
        "[Profile0]\nName=default-release\nIsRelative=1\nPath=Profiles/abc.default-release\n\n"
        "[Install308046B0AF4A39CB]\nDefault=Profiles/abc.default-release\nLocked=1\n\n"
        "[Profile1]\nName=default\nIsRelative=1\nPath=Profiles/zz.default\nDefault=1\n")
    monkeypatch.setattr(bd, "BROWSERS", {
        "chrome": {**bd.BROWSERS["chrome"], "exe": [chrome_exe], "user_data": ud},
        "edge": {**bd.BROWSERS["edge"], "exe": [tmp_path / "missing.exe"]},
        "brave": {**bd.BROWSERS["brave"], "exe": [tmp_path / "missing.exe"]},
        "firefox": {**bd.BROWSERS["firefox"], "exe": [ff_exe], "user_data": ff},
    })
    monkeypatch.setattr(bd, "_running", lambda: {"chrome.exe"})
    return tmp_path


def test_no_browser_installed(monkeypatch, tmp_path):
    monkeypatch.setattr(bd, "BROWSERS", {k: {**v, "exe": [tmp_path / "none.exe"]} for k, v in bd.BROWSERS.items()})
    assert bd.discover([])["browsers"] == []


def test_profiles_and_identity_from_the_browser(browsers):
    r = bd.discover([])["browsers"]
    assert [b["key"] for b in r] == ["chrome", "firefox"]  # only installed ones
    chrome = r[0]
    assert chrome["running"] and not chrome["connected"] and not chrome["can_automate"] and "extension" in chrome["limitation"]
    assert [p["name"] for p in chrome["profiles"]] == ["Work", "Development", "Personal"]  # last used first
    dev = next(p for p in chrome["profiles"] if p["name"] == "Development")
    assert dev["email"] is None and dev["identity"] is None  # no identity is claimed when the browser has none
    firefox = r[1]
    assert not firefox["running"] and firefox["capabilities"] == [] and "not supported" in firefox["limitation"]


def test_connected_extension_matched_by_browser_account(browsers):
    conns = [{"install_id": "i-work", "browser": "Chrome", "profile_label": "Work laptop", "profile_email": "ME@company.com"},
             {"install_id": "i-x", "browser": "Chrome", "profile_label": "Unknown", "profile_email": ""}]
    chrome = bd.discover(conns)["browsers"][0]
    work = next(p for p in chrome["profiles"] if p["name"] == "Work")
    assert work["connected"] and work["install_id"] == "i-work"
    assert not next(p for p in chrome["profiles"] if p["name"] == "Personal")["connected"]
    extra = [p for p in chrome["profiles"] if p["install_id"] == "i-x"]
    assert extra and extra[0]["id"] is None and extra[0]["name"] == "Unknown"  # listed on its own, not guessed
    assert chrome["can_automate"]


def test_launch_uses_arguments_not_a_shell(browsers, monkeypatch):
    started = []
    monkeypatch.setattr(bd.subprocess, "Popen", lambda args, **k: started.append(args))
    assert bd.launch("chrome", "Profile 1", "https://youtube.com")["ok"]
    assert started[0][1:] == ["--profile-directory=Profile 1", "https://youtube.com"]
    assert bd.launch("chrome", "x & calc", None)["code"] == "bad_profile"
    assert bd.launch("chrome", None, "file:///C:/x")["code"] == "bad_url"
    assert bd.launch("opera", None, None)["code"] == "unknown_browser"


def test_firefox_profiles_are_told_apart_and_the_main_one_is_first(browsers):
    firefox = next(b for b in bd.discover([])["browsers"] if b["key"] == "firefox")
    assert [(p["name"], p["last_used"]) for p in firefox["profiles"]] == [("default-release", True), ("default", False)]


def test_a_second_firefox_profile_opens_by_name_next_to_a_running_firefox(browsers, monkeypatch):
    started = []
    monkeypatch.setattr(bd.subprocess, "Popen", lambda args, **k: started.append(args))
    assert bd.launch("firefox", "Profiles/zz.default", "https://youtube.com")["ok"]
    assert started[0][1:] == ["-no-remote", "-P", "default", "https://youtube.com"]
    assert bd.launch("firefox", "Profiles/abc.default-release", None)["ok"] and started[1][1:] == ["-no-remote", "-P", "default-release"]
    # only a profile this PC lists is opened: a made-up path or a name that looks like an option is refused
    assert bd.launch("firefox", "Profiles/nope", None)["code"] == "bad_profile"
    assert bd.launch("firefox", "../../evil", None)["code"] == "bad_profile"
    assert len(started) == 2


def test_browser_op_relays_and_refuses_unknown(monkeypatch):
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    seen = []

    async def fake(install_id, op, args, timeout=60):
        seen.append((install_id, op, args))
        return {"ok": True, "url": "https://www.youtube.com/", "title": "YouTube"}
    monkeypatch.setattr(mail_bridge.bridge, "request", fake)
    r = client.post("/browser/op", json={"op": "navigate", "install_id": "i1", "args": {"url": "https://www.youtube.com"}}).json()
    assert r["title"] == "YouTube" and seen[0][1] == "navigate"
    assert client.post("/browser/op", json={"op": "eval_js", "install_id": "i1", "args": {}}).status_code == 400
    assert client.post("/browser/op", json={"op": "click", "args": {}}).status_code == 400  # no profile chosen


def test_screenshot_is_uploaded_not_returned(monkeypatch):
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})

    async def fake(install_id, op, args, timeout=60):
        return {"ok": True, "url": "https://x.example", "image_base64": "/9j/4AAQSkZJRg=="}
    monkeypatch.setattr(mail_bridge.bridge, "request", fake)
    uploaded = []
    monkeypatch.setattr("agent.main._fm.upload", lambda path, url, token, cid: uploaded.append((Path(path).name, cid)) or {"file_id": "f1", "size": 10})
    r = client.post("/browser/op", json={"op": "screenshot", "install_id": "i1", "command_id": 9, "backend_url": "https://srv", "token": "t"}).json()
    assert r["file_id"] == "f1" and "image_base64" not in r and uploaded[0][1] == 9
