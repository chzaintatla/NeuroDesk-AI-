"""Phase 13: the checks around installing software. Pure rules (catalog, versions, compatibility, signers), the install flow with winget
stubbed (nothing is ever installed by these tests), read-only calls to the real winget, and an opt-in live download check."""
import os

import pytest

from agent.services import software as sw, software_catalog as cat

ANY = {"id": "AnyDesk.AnyDesk", "name": "AnyDesk", "version": "9.8.3", "publisher": "AnyDesk Software GmbH", "installer_url": "https://download.anydesk.com/AnyDesk.exe",
       "installer_sha256": "ab" * 32, "installer_type": "exe", "installer_https": True}
PROFILE = {"os": "Windows 11", "build": "10.0.22631.0", "architecture": "AMD64", "free_disk_gb": 40.0, "is_admin": False, "system_drive": "C:"}


# ---------------------------------------------------------------- pure rules

def test_the_ten_curated_apps():
    assert len(cat.CURATED) == 10
    for want in ("anydesk", "vscode", "cursor", "antigravity", "chrome", "python", "node", "git", "zoom", "whatsapp"):
        e = cat.CURATED[want]
        assert e["id"] and e["publisher"] and e["official_url"].startswith("https://") and e["signers"], want
    assert cat.curated_for("VS Code")["key"] == "vscode" and cat.curated_for(" Node.JS ")["id"] == "OpenJS.NodeJS.LTS"
    assert cat.curated_for("Microsoft.VisualStudioCode")["key"] == "vscode"           # by package id too
    assert cat.curated_for("obs studio") is None and cat.curated_for("") is None
    assert cat.CURATED["whatsapp"]["source"] == "msstore"


def test_version_choice():
    v = ["3.0.0-beta.2", "2.56.0.4", "2.56.0.3", "3.0.0-rc1", "2.55.0.5", "2.9"]
    assert cat.pick_version(v) == "2.56.0.4"                                     # newest stable, previews skipped, 2.56 > 2.9
    assert cat.pick_version(v, allow_prerelease=True) == "3.0.0-rc1" or cat.pick_version(v, allow_prerelease=True).startswith("3.0.0")
    assert cat.pick_version(v, "3.0.0-beta.2") == "3.0.0-beta.2"                 # a preview only when asked for by name
    assert cat.pick_version(v, "2.55") == "2.55.0.5" and cat.pick_version(v, "v2.56.0.3") == "2.56.0.3"
    assert cat.pick_version(v, "9.9") is None and cat.pick_version([]) is None
    assert cat.pick_version(["1.9", "1.10", "1.10.1"]) == "1.10.1"               # numbers, not text, are compared
    for pre in ("1.0-beta", "2.0.0-insiders", "1.2.3-nightly.20240101", "4.0-RC2", "5.0-preview3", "1.0-dev", "9.0-canary"):
        assert cat.is_prerelease(pre), pre
    for ok in ("1.0.0", "2.56.0.4", "10.0.19045"):
        assert not cat.is_prerelease(ok), ok


def test_parse_versions_table():
    text = "Found Git [Git.Git]\nVersion\n--------\n2.56.0.4\n2.56.0.3\n2.55.0\n"
    assert cat.parse_versions(text) == ["2.56.0.4", "2.56.0.3", "2.55.0"] and cat.parse_versions("") == []


def test_compatibility_rules():
    assert cat.compatibility(PROFILE, {}, 50_000_000)["ok"]
    r = cat.compatibility(PROFILE, {"installer_architecture": "arm64"}, None)
    assert not r["ok"] and "ARM64" in r["blocking"][0]
    r = cat.compatibility({**PROFILE, "architecture": "ARM64"}, {"installer_architecture": "x64"}, None)
    assert r["ok"] and "emulation" in r["warnings"][0]
    r = cat.compatibility(PROFILE, {"minimum_os_version": "10.0.26100.0"}, None)
    assert not r["ok"] and "26100" in r["blocking"][0] and "22631" in r["blocking"][0]
    assert cat.compatibility(PROFILE, {"minimum_os_version": "10.0.17763.0"}, None)["ok"]
    r = cat.compatibility({**PROFILE, "free_disk_gb": 0.5}, {}, 500_000_000)         # 0.5 GB free, needs ~1 GB
    assert not r["ok"] and "Not enough free disk space on C:" in r["blocking"][0]
    r = cat.compatibility({**PROFILE, "free_disk_gb": 2.5}, {}, 600 * 1024 ** 2)      # needs ~1.8 GB: allowed, but tight
    assert r["ok"] and "tight" in r["warnings"][0]
    assert cat.compatibility({**PROFILE, "free_disk_gb": 0.1}, {}, None)["ok"]       # size unknown: not guessed


def test_admin_hint_and_os_build():
    assert cat.admin_hint("msi") == "yes" and cat.admin_hint("wix") == "yes" and cat.admin_hint("msix") == "no"
    assert cat.admin_hint("inno") == "maybe" and cat.admin_hint("exe", "msstore") == "no"
    assert cat.os_build_number("10.0.19045") == 19045 and cat.os_build_number("10.0.26300.0") == 26300 and cat.os_build_number("") == 0


def test_signer_must_be_the_publisher():
    anydesk = cat.curated_for("anydesk")
    assert cat.signer_ok("AnyDesk Software GmbH", "AnyDesk Software GmbH", anydesk)
    assert not cat.signer_ok("Totally Legit Software Ltd", "AnyDesk Software GmbH", anydesk)
    assert not cat.signer_ok("", "AnyDesk Software GmbH", anydesk)
    assert cat.signer_ok("Johannes Schindelin", "The Git Development Community", cat.curated_for("git"))   # Git for Windows' real signer
    assert cat.signer_ok("Videolan Org", "VideoLAN") is False or cat.signer_ok("VideoLAN", "VideoLAN")
    assert cat.signer_ok("Igor Pavlov", "Igor Pavlov") and not cat.signer_ok("Evil Corp", "Igor Pavlov")
    assert not cat.signer_ok("Anything", "Inc")                                        # a publisher with no real name words is never matched


# ---------------------------------------------------------------- verifying a downloaded installer

def test_installer_check_needs_hash_signature_and_publisher(monkeypatch):
    good = {"signature": "Valid", "signer": "CN=AnyDesk Software GmbH, O=AnyDesk Software GmbH, C=DE", "sha256": "AB" * 32, "hash_matches": True}
    monkeypatch.setattr(sw, "validate_installer", lambda path, sha: good)
    cur = cat.curated_for("anydesk")
    ok = sw.verify_installer_file("C:\\x\\a.exe", "ab" * 32, "AnyDesk Software GmbH", cur)
    assert ok["verified"] and ok["signer"] == "AnyDesk Software GmbH" and "error" not in ok
    for change, needle in (({"hash_matches": False}, "checksum does not match"), ({"signature": "NotSigned"}, "signature is not valid"),
                           ({"signature": "HashMismatch"}, "signature is not valid"), ({"signer": "CN=Someone Else Ltd"}, "not by AnyDesk Software GmbH")):
        monkeypatch.setattr(sw, "validate_installer", lambda path, sha, c=change: {**good, **c})
        r = sw.verify_installer_file("C:\\x\\a.exe", "ab" * 32, "AnyDesk Software GmbH", cur)
        assert not r["verified"] and r["code"] == "verification_failed" and needle in r["error"] and r["error"].startswith("NeuroDesk did not run the installer"), needle
    monkeypatch.setattr(sw, "validate_installer", lambda path, sha: {**good, "hash_matches": None})
    assert "no checksum to compare" in sw.verify_installer_file("C:\\x\\a.exe", None, "AnyDesk Software GmbH", cur)["error"]   # a manifest without a hash is not trusted


# ---------------------------------------------------------------- the flow, with winget stubbed

class Flow:
    """Stubs winget and the PC; records what would have been downloaded and installed."""
    def __init__(self, monkeypatch, *, compat_ok=True, verify_ok=True, installed=False, installed_version=None):
        self.calls, self.m = [], monkeypatch
        prep = {"ok": True, "curated": True, "package": dict(ANY), "version": "9.8.3", "available_versions": ["9.8.3"], "skipped_prereleases": [], "size_bytes": 8_000_000,
                "compatibility": {"ok": compat_ok, "blocking": [] if compat_ok else ["No room."], "warnings": []}, "profile": {}, "requires_admin": "maybe",
                "installed": installed, "installed_version": installed_version, "update_available": bool(installed and installed_version not in (None, "9.8.3")),
                "official_url": "https://anydesk.com/en/downloads/windows", "source": "winget"}
        monkeypatch.setattr(sw, "prepare", lambda *a, **k: prep)
        monkeypatch.setattr(sw, "download_and_verify", lambda *a, **k: self.calls.append("download") or (
            {"ok": True, "verified": True, "signer": "AnyDesk Software GmbH", "signature": "Valid", "hash_matches": True} if verify_ok
            else {"ok": False, "verified": False, "code": "verification_failed", "error": "NeuroDesk did not run the installer: its checksum does not match the one in the package's manifest."}))
        monkeypatch.setattr(sw, "install", lambda pkg, **k: self.calls.append(("install", pkg, k)) or {"ok": True, "status": "installed_verified", "package": ANY, "verification": {"installed": True}})


def test_a_pc_that_cannot_run_it_downloads_nothing(monkeypatch):
    f = Flow(monkeypatch, compat_ok=False)
    r = sw.install_verified("AnyDesk.AnyDesk")
    assert not r["ok"] and r["status"] == "incompatible" and "No room." in r["error"] and f.calls == []


def test_a_failed_check_means_the_installer_never_runs(monkeypatch):
    f = Flow(monkeypatch, verify_ok=False)
    r = sw.install_verified("AnyDesk.AnyDesk")
    assert not r["ok"] and r["status"] == "verification_failed" and "checksum" in r["error"]
    assert f.calls == ["download"]                                                    # downloaded to a temp folder, checked, and that is all


def test_verified_install_runs_the_exact_version_after_the_check(monkeypatch):
    f = Flow(monkeypatch)
    r = sw.install_verified("AnyDesk.AnyDesk", scope="user")
    assert r["ok"] and r["status"] == "installed_verified" and r["download_check"]["signer"] == "AnyDesk Software GmbH"
    assert f.calls[0] == "download" and f.calls[1][0] == "install" and f.calls[1][2]["version"] == "9.8.3" and f.calls[1][2]["scope"] == "user"


def test_already_installed_is_not_installed_again(monkeypatch):
    f = Flow(monkeypatch, installed=True, installed_version="9.8.3")
    r = sw.install_verified("AnyDesk.AnyDesk")
    assert r["status"] == "already_installed" and r["installed_version"] == "9.8.3" and f.calls == []


def test_update_of_an_installed_app_is_verified_too(monkeypatch):
    f = Flow(monkeypatch, installed=True, installed_version="9.5.0")
    r = sw.install_verified("AnyDesk.AnyDesk", upgrade=True)
    assert r["ok"] and f.calls[0] == "download" and f.calls[1][2]["upgrade"] is True


def test_store_apps_go_through_the_store(monkeypatch):
    runs = []
    monkeypatch.setattr(sw.terminal, "run_once", lambda *a, **k: runs.append(a[1]) or {"stdout": "Successfully installed", "stderr": "", "exit_code": 0})
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": True, "winget": None, "apps": [{"name": "WhatsApp", "version": "2.2"}]})
    r = sw.install_verified("whatsapp")
    assert r["ok"] and r["package"]["source"] == "msstore" and r["download_check"]["via"] == "Microsoft Store"
    assert "--source msstore" in runs[0] and "9NKSQGP7F2NH" in runs[0] and "--silent" in runs[0]


def test_unsafe_installer_address_is_refused(monkeypatch):
    f = Flow(monkeypatch)
    prep = sw.prepare("x")
    prep["package"]["installer_url"] = "http://example.com/a.exe"
    with pytest.raises(sw.SoftwareError) as e:
        sw.install_verified("AnyDesk.AnyDesk")
    assert e.value.code == "untrusted_source" and f.calls == []


def test_install_adds_the_version_to_winget_args(monkeypatch):
    seen = []
    monkeypatch.setattr(sw, "details", lambda pkg: {"installer_https": True, "name": "AnyDesk", "id": pkg})
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": False, "winget": None, "apps": []})
    monkeypatch.setattr(sw.terminal, "run_once", lambda kind, text, **k: seen.append(text) or {"stdout": "", "stderr": "", "exit_code": 1})
    sw.install("AnyDesk.AnyDesk", version="9.8.3")
    assert "--version 9.8.3" in seen[0] and "--exact" in seen[0] and "--silent" in seen[0]


def test_upgradable_and_version_use_wingets_tables(monkeypatch):
    table = "Name  Id         Version Available Source\n----------------------------------------\nGit   Git.Git    2.55    2.56      winget\nVLC   VideoLAN.VLC 3.0.20 3.0.21   winget\n"
    monkeypatch.setattr(sw, "_winget", lambda args, timeout=120: (0, table))
    r = sw.upgradable()
    assert r["count"] == 2 and r["packages"][0] == {"name": "Git", "id": "Git.Git", "version": "2.55", "available": "2.56"}
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": True, "winget": {"name": "AnyDesk", "version": "9.8.1", "available": "9.8.3", "source": "winget"}, "apps": []})
    v = sw.installed_version("anydesk")
    assert v["installed"] and v["version"] == "9.8.1" and v["available"] == "9.8.3" and v["update_available"]


def test_profile_is_cached_but_disk_is_fresh(monkeypatch):
    calls = []
    monkeypatch.setattr(sw, "system_profile", lambda: calls.append(1) or {"os": "Windows 11", "architecture": "AMD64", "free_disk_gb": 999})
    sw._PROFILE["data"] = None
    a, b = sw.cached_profile(), sw.cached_profile()
    assert len(calls) == 1 and a["os"] == b["os"]
    assert a["free_disk_gb"] != 999 and a["system_drive"]                              # read from the system drive each time, not from the cache
    sw.cached_profile(force=True)
    assert len(calls) == 2


# ---------------------------------------------------------------- the real winget (read-only: nothing is installed)

needs_winget = pytest.mark.skipif(not sw.winget_path(), reason="winget is needed")


@needs_winget
def test_real_prepare_for_curated_apps_reads_winget():
    try:
        r = sw.prepare("AnyDesk")
    except sw.SoftwareError as exc:
        pytest.skip("winget could not answer: " + exc.message)
    assert r["ok"] and r["curated"] and r["package"]["id"] == "AnyDesk.AnyDesk" and r["package"]["publisher"] == "AnyDesk Software GmbH"
    assert r["package"]["installer_url"].startswith("https://") and len(r["package"]["installer_sha256"]) == 64
    assert r["version"] and r["compatibility"]["ok"] in (True, False) and r["profile"]["architecture"]
    assert r["requires_admin"] in ("yes", "no", "maybe") and r["official_url"].startswith("https://anydesk.com")


@needs_winget
def test_real_versions_skip_previews_for_python():
    try:
        versions = sw.list_versions("Python.Python.3.13")
    except sw.SoftwareError as exc:
        pytest.skip(exc.message)
    assert versions and cat.pick_version(versions) and not cat.is_prerelease(cat.pick_version(versions))


@needs_winget
def test_real_store_app_is_found():
    try:
        r = sw.prepare("whatsapp")
    except sw.SoftwareError as exc:
        pytest.skip(exc.message)
    assert r["source"] == "msstore" and r["package"]["publisher"] and r["requires_admin"] == "no"


@needs_winget
def test_real_unknown_name_gets_candidates_not_a_guess():
    try:
        r = sw.prepare("obs studio")
    except sw.SoftwareError as exc:
        pytest.skip(exc.message)
    assert r["curated"] is False and r.get("candidates") and "package" not in r


@pytest.mark.skipif(os.environ.get("NEURODESK_LIVE") != "1" or not sw.winget_path(), reason="live download check: set NEURODESK_LIVE=1 (downloads ~9 MB, installs nothing)")
def test_live_download_is_checked_by_hash_and_signature():
    r = sw.prepare("AnyDesk")
    cur = cat.curated_for("anydesk")
    good = sw.download_and_verify("AnyDesk.AnyDesk", r["version"], r["package"]["installer_sha256"], r["package"]["publisher"], cur)
    assert good["verified"] and good["signature"] == "Valid" and good["signer"] == "AnyDesk Software GmbH" and good["hash_matches"] is True
    bad = sw.download_and_verify("AnyDesk.AnyDesk", r["version"], "0" * 64, r["package"]["publisher"], cur)
    assert not bad["verified"] and "checksum does not match" in bad["error"]


def test_chocolatey_fallback_lists_but_never_installs(monkeypatch):
    monkeypatch.setattr(sw, "choco_path", lambda: "C:\choco.exe")

    class R:
        stdout = "obscure-tool|1.2.3\nbad name!|9\nanother.tool|0.1\n"
    ran = []
    monkeypatch.setattr(sw.subprocess, "run", lambda cmd, **k: ran.append(cmd) or R())
    got = sw.choco_search("obscure tool")
    assert [g["id"] for g in got] == ["obscure-tool", "another.tool"] and got[0]["command"] == "choco install obscure-tool -y"
    assert ran and ran[0][1] == "search" and "install" not in ran[0]                  # it only searched
    monkeypatch.setattr(sw, "choco_path", lambda: None)
    assert sw.choco_search("obscure tool") == []                                      # not installed: no fallback
    monkeypatch.setattr(sw, "choco_path", lambda: "C:\choco.exe")
    assert sw.choco_search("x; rm -rf /") == []                                       # odd names are not passed on


def test_prepare_falls_back_to_chocolatey_only_when_winget_has_nothing(monkeypatch):
    monkeypatch.setattr(sw, "find", lambda name: {"ok": True, "candidates": [], "exact": False, "count": 0})
    monkeypatch.setattr(sw, "choco_search", lambda name: [{"id": "obscure-tool", "version": "1", "command": "choco install obscure-tool -y"}])
    r = sw.prepare("obscure tool")
    assert r["curated"] is False and r["chocolatey"][0]["id"] == "obscure-tool" and "package" not in r


def test_picking_from_a_list_prepares_that_exact_id(monkeypatch):
    seen = []
    monkeypatch.setattr(sw, "details", lambda pkg: seen.append(pkg) or {"id": pkg, "name": "OBS Studio", "version": "31", "publisher": "OBS Project", "installer_url": "https://x/y.exe",
                                                                        "installer_sha256": "a" * 64, "installer_type": "exe"})
    monkeypatch.setattr(sw, "list_versions", lambda pkg, source="winget": ["31", "32-beta1"])
    monkeypatch.setattr(sw, "cached_profile", lambda force=False: PROFILE)
    monkeypatch.setattr(sw, "installer_size", lambda url: 100_000_000)
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": False, "winget": None, "apps": []})
    r = sw.prepare("OBSProject.OBSStudio")
    assert seen[0] == "OBSProject.OBSStudio" and r["curated"] is False and r["version"] == "31" and r["skipped_prereleases"] == ["32-beta1"]
    assert r["size_bytes"] == 100_000_000 and r["compatibility"]["ok"]


def test_uninstall_retries_as_administrator_when_the_plain_one_is_not_enough(monkeypatch):
    state = {"installed": True}
    ran = []
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": state["installed"], "winget": {"id": pkg} if state["installed"] else None, "apps": []})
    monkeypatch.setattr(sw.terminal, "run_once", lambda kind, text, **k: ran.append("plain") or {"stdout": "Uninstall failed with exit code: 1603", "stderr": "", "exit_code": 1603})

    def elevated(kind, text, **k):
        ran.append("admin")
        state["installed"] = False
        return {"ok": True, "stdout": "Successfully uninstalled", "exit_code": 0}
    monkeypatch.setattr(sw.terminal, "run_elevated", elevated)
    r = sw.uninstall("Zoom.Zoom")
    assert r["ok"] and r["status"] == "uninstalled_verified" and r["used_administrator"] and ran == ["plain", "admin"]


def test_uninstall_that_works_plain_never_asks_for_administrator(monkeypatch):
    state = {"installed": True}
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": state["installed"], "winget": None, "apps": []})

    def plain(kind, text, **k):
        state["installed"] = False
        return {"stdout": "", "stderr": "", "exit_code": 0}
    monkeypatch.setattr(sw.terminal, "run_once", plain)
    monkeypatch.setattr(sw.terminal, "run_elevated", lambda *a, **k: pytest.fail("no administrator prompt was needed"))
    r = sw.uninstall("Zoom.Zoom")
    assert r["ok"] and not r["used_administrator"]


def test_declined_administrator_prompt_leaves_it_installed_and_says_why(monkeypatch):
    monkeypatch.setattr(sw, "check_installed", lambda pkg=None, name=None: {"installed": True, "winget": {"id": pkg}, "apps": []})
    monkeypatch.setattr(sw.terminal, "run_once", lambda *a, **k: {"stdout": "", "stderr": "", "exit_code": 1603})
    monkeypatch.setattr(sw.terminal, "run_elevated", lambda *a, **k: {"ok": False, "code": "elevation_denied", "error": "declined"})
    r = sw.uninstall("Zoom.Zoom")
    assert not r["ok"] and r["status"] == "still_installed" and "not given" in r["error"]
