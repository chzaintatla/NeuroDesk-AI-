"""SoftwareInstallationManager: finding, installing, updating, removing and verifying software, and Windows services.

Package source: the Windows Package Manager (winget) with its "winget" community repository. A package is chosen by
its exact id; its manifest names the publisher, the installer address and the installer's SHA256, and winget refuses
an installer whose hash does not match. NeuroDesk adds: the installer must come from an https address, and the
publisher and installer host are shown to the user before anything is installed.

Installing is never reported as done because a program started: afterwards winget's own installed list is read
again and the PC's app list is checked for the app's version and folder.

Installers that need administrator rights make Windows show its UAC prompt on the PC (winget asks for it); it cannot
be answered from the phone, and if it is declined the install fails and that is reported.
"""
import json
import re
import shutil
import subprocess
from pathlib import Path
from typing import Optional
from urllib.parse import urlparse

from agent.services import terminal

_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.+_-]{1,120}$")
_FLAGS = ["--accept-source-agreements", "--disable-interactivity"]
# common names → winget ids (checked with "winget show" before use; anything else is searched)
KNOWN = {"anydesk": "AnyDesk.AnyDesk", "git": "Git.Git", "python": "Python.Python.3.13", "python 3": "Python.Python.3.13",
         "vs code": "Microsoft.VisualStudioCode", "vscode": "Microsoft.VisualStudioCode", "visual studio code": "Microsoft.VisualStudioCode",
         "7-zip": "7zip.7zip", "7zip": "7zip.7zip", "7 zip": "7zip.7zip", "chrome": "Google.Chrome", "google chrome": "Google.Chrome",
         "firefox": "Mozilla.Firefox", "node": "OpenJS.NodeJS.LTS", "nodejs": "OpenJS.NodeJS.LTS", "node.js": "OpenJS.NodeJS.LTS",
         "notepad++": "Notepad++.Notepad++", "vlc": "VideoLAN.VLC", "powershell 7": "Microsoft.PowerShell", "pwsh": "Microsoft.PowerShell",
         "postman": "Postman.Postman", "docker": "Docker.DockerDesktop", "teamviewer": "TeamViewer.TeamViewer", "zoom": "Zoom.Zoom",
         "java": "EclipseAdoptium.Temurin.21.JDK", "jdk": "EclipseAdoptium.Temurin.21.JDK", "github cli": "GitHub.cli", "winrar": "RARLab.WinRAR", "cursor": "Anysphere.Cursor", "antigravity": "Google.Antigravity", "whatsapp": "WhatsApp.WhatsApp"}
# no official winget package; the official instructions are pointed to instead
NOT_IN_WINGET = {"flutter": "https://docs.flutter.dev/get-started/install/windows"}
REMOTE_ACCESS = re.compile(r"anydesk|teamviewer|rustdesk|chrome remote desktop|vnc|splashtop|remote", re.I)
CRITICAL_SERVICES = {"windefend", "mpssvc", "wuauserv", "eventlog", "rpcss", "lanmanserver", "lanmanworkstation", "dnscache", "dhcp",
                     "samss", "lsm", "winmgmt", "cryptsvc", "bfe", "termservice", "wscsvc", "securityhealthservice", "sense"}


class SoftwareError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code, self.message = code, message


def winget_path() -> Optional[str]:
    return shutil.which("winget")


def _winget(args: list, timeout: int = 120) -> tuple:
    exe = winget_path()
    if not exe:
        raise SoftwareError("no_winget", "The Windows Package Manager (winget) is not available on this PC. Install \"App Installer\" from the Microsoft Store.")
    try:
        r = subprocess.run([exe, *args], capture_output=True, text=True, timeout=timeout, encoding="utf-8", errors="replace",
                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except subprocess.TimeoutExpired:
        raise SoftwareError("timeout", "winget did not answer in time (no internet, or its source is updating).")
    return r.returncode, _clean(r.stdout)


def _clean(text: str) -> str:
    """winget draws spinners and progress bars with \\r and block characters; keep the text."""
    lines = []
    for raw in (text or "").replace("\r\n", "\n").split("\n"):
        part = raw.split("\r")[-1]
        part = re.sub(r"[█▒░▀-▟]+", "", part).strip()
        if part and not re.fullmatch(r"[-\\|/ ]+", part):
            lines.append(part)
    return "\n".join(lines)


def _valid_id(pkg: str) -> str:
    if not _ID.match(pkg or ""):
        raise SoftwareError("bad_args", "That is not a valid package id.")
    return pkg


def parse_table(text: str) -> list:
    """winget's "Name  Id  Version  Source" table into rows (columns found from the header)."""
    lines = text.split("\n")
    head = next((i for i, l in enumerate(lines) if re.match(r"^Name\s+Id\s+Version", l)), None)
    if head is None:
        return []
    h = lines[head]
    cols = [(m.group(0), m.start()) for m in re.finditer(r"\S+", h)]
    rows = []
    for l in lines[head + 1:]:
        if re.fullmatch(r"-+", l.replace(" ", "")) or not l.strip():
            continue
        row = {}
        for i, (name, start) in enumerate(cols):
            end = cols[i + 1][1] if i + 1 < len(cols) else None
            row[name.lower()] = l[start:end].strip() if len(l) > start else ""
        if row.get("id"):
            rows.append(row)
    return rows


def parse_show(text: str) -> dict:
    info, section = {}, None
    m = re.search(r"Found (.+?) \[(.+?)\]", text)
    if m:
        info["name"], info["id"] = m.group(1), m.group(2)
    for line in text.split("\n"):
        mm = re.match(r"^\s*([A-Za-z][A-Za-z0-9 ]+?):\s*(.*)$", line)
        if not mm:
            continue
        key, val = mm.group(1).strip().lower().replace(" ", "_"), mm.group(2).strip()
        if key == "installer":
            section = "installer"
            continue
        if val:
            info[("installer_" + key) if section == "installer" and not key.startswith("installer") else key] = val
    return info


def find(name: str) -> dict:
    """Which package is meant: a known id (checked), or the search results to choose from."""
    want = (name or "").strip().lower()
    if not want or len(want) > 100:
        raise SoftwareError("bad_args", "Which software?")
    if want in NOT_IN_WINGET:
        return {"ok": True, "candidates": [], "official_instructions": NOT_IN_WINGET[want],
                "message": f"{name} is not in the Windows Package Manager; its official installation instructions are at {NOT_IN_WINGET[want]}."}
    if want in KNOWN:
        return {"ok": True, "candidates": [details(KNOWN[want])], "exact": True}
    code, out = _winget(["search", name, "--source", "winget", *_FLAGS])
    rows = parse_table(out)
    return {"ok": True, "candidates": rows[:8], "exact": False, "count": len(rows)}


def details(pkg: str) -> dict:
    pkg = _valid_id(pkg)
    code, out = _winget(["show", "--id", pkg, "--exact", "--source", "winget", *_FLAGS])
    info = parse_show(out)
    if not info.get("id"):
        raise SoftwareError("not_found", f"No package with the id {pkg} is in the winget source.")
    url = info.get("installer_url") or info.get("installer_url_") or ""
    host = urlparse(url).hostname or ""
    # the vendor's own sites, as the manifest lists them (publisher / homepage / release notes / support links)
    vendor = {".".join((urlparse(v).hostname or "").split(".")[-2:]) for k, v in info.items()
              if isinstance(v, str) and v.startswith("http") and not k.startswith("installer")}
    vendor.discard("")
    info.update({
        "source": "winget",
        "installer_https": url.lower().startswith("https://"),
        "installer_host": host,
        "vendor_domains": sorted(vendor),
        "installer_from_vendor_domain": bool(host and ".".join(host.split(".")[-2:]) in vendor),
        "has_sha256": bool(info.get("installer_sha256")),
        "remote_access": bool(REMOTE_ACCESS.search(f"{info.get('name', '')} {info.get('tags', '')} {info.get('description', '')}")),
    })
    return info


def check_installed(pkg: Optional[str] = None, name: Optional[str] = None) -> dict:
    """Installed? From winget's own installed list (by exact id) and the PC's app list (by name)."""
    result = {"ok": True, "installed": False, "winget": None, "apps": []}
    if pkg:
        code, out = _winget(["list", "--id", _valid_id(pkg), "--exact", *_FLAGS])
        rows = parse_table(out)
        if rows:
            result["installed"] = True
            result["winget"] = rows[0]
    if name:
        from agent.services import app_inventory
        apps = app_inventory.get_installed_applications()["applications"]
        key = name.lower()
        hits = [a for a in apps if key in a["name"].lower()]
        result["apps"] = [{k: a.get(k) for k in ("name", "version", "publisher", "install_location", "app_id")} for a in hits[:5]]
        result["installed"] = result["installed"] or bool(hits)
    return result


def install(pkg: str, scope: Optional[str] = None, upgrade: bool = False, on_output=None, version: Optional[str] = None) -> dict:
    """Installs (or upgrades) the exact package, then checks it really is installed."""
    info = details(pkg)
    if not info["installer_https"]:
        raise SoftwareError("untrusted_source", f"The installer address for {pkg} is not https, so NeuroDesk will not install it.")
    before = check_installed(pkg, info.get("name"))
    if before["installed"] and not upgrade:
        return {"ok": True, "status": "already_installed", "package": _brief(info), "verification": before}
    args = ["upgrade" if upgrade else "install", "--id", pkg, "--exact", "--source", "winget", "--silent",
            "--accept-package-agreements", *_FLAGS]
    if scope in ("user", "machine"):
        args += ["--scope", scope]
    if version:
        args += ["--version", version]
    cmdline = "winget " + " ".join(args)
    res = terminal.run_once("powershell", "& winget " + " ".join(_ps(a) for a in args), timeout=1800, on_output=on_output)
    out = _clean(res.get("stdout", "") + "\n" + res.get("stderr", ""))
    code = res.get("exit_code")
    restart = bool(re.search(r"restart|reboot", out, re.I))
    after = check_installed(pkg, info.get("name"))
    if res.get("state") == "cancelled":
        status = "cancelled"
    elif res.get("timed_out"):
        status = "unknown"
    elif after["installed"] and (code == 0 or upgrade):
        status = "installed_verified" if (after.get("winget") or after.get("apps")) else "installed_unverified"
    elif after["installed"]:
        status = "installed_with_errors"
    elif re.search(r"cancel+ed by the user|1223|user (declined|cancel)", out, re.I):
        status = "blocked_by_uac"
    else:
        status = "failed"
    return {"ok": status in ("installed_verified", "installed_unverified", "installed_with_errors"), "status": status, "package": _brief(info),
            "command": cmdline, "exit_code": code, "exit_code_hex": (f"0x{code & 0xFFFFFFFF:08X}" if isinstance(code, int) else None),
            "requires_restart": restart, "output_tail": out[-3000:], "verification": after,
            **({} if status != "failed" else {"code": "install_failed", "error": _failure(out, code)})}


def uninstall(pkg: str, on_output=None) -> dict:
    """Removes the exact package. Programs installed for the whole PC (most .msi installers) cannot be removed without administrator
    rights, which a plain winget call does not have (Windows error 1730 / exit 1603): when it is still installed afterwards the same
    uninstall is retried once as administrator, and Windows shows its UAC prompt on the PC. Declined or unanswered, it stays installed
    and the result says so."""
    pkg = _valid_id(pkg)
    before = check_installed(pkg)
    if not before["installed"]:
        return {"ok": False, "code": "not_installed", "error": f"{pkg} is not installed (according to winget)."}
    args = ["uninstall", "--id", pkg, "--exact", "--silent", *_FLAGS]
    cmd = "& winget " + " ".join(_ps(a) for a in args)
    res = terminal.run_once("powershell", cmd, timeout=900, on_output=on_output)
    after = check_installed(pkg)
    elevated = None
    if after["installed"] and not res.get("timed_out") and res.get("state") != "cancelled":
        if on_output:
            on_output({"stdout": "Needs administrator rights: asking Windows (approve the prompt on the PC)…", "stderr": ""})
        elevated = terminal.run_elevated("powershell", cmd, timeout=900)
        after = check_installed(pkg)
    ok = not after["installed"]
    tail = _clean(res.get("stdout", "") + "\n" + res.get("stderr", "") + ("\n" + str(elevated.get("stdout", "")) if elevated else ""))[-3000:]
    out = {"ok": ok, "status": "uninstalled_verified" if ok else "still_installed", "exit_code": res.get("exit_code"), "output_tail": tail, "verification": after,
           "used_administrator": bool(elevated and elevated.get("ok")), "elevation": elevated}
    if not ok:
        declined = bool(elevated and elevated.get("code") in ("elevation_denied", "elevation_timeout"))
        out.update({"code": "uninstall_failed", "error": ("Windows asked for administrator approval on the PC and it was not given, so it is still installed."
                                                          if declined else "It is still listed as installed after the uninstall.")})
    return out


def _failure(out: str, code) -> str:
    for pat, text in ((r"no internet|network|0x80072ee7|could not resolve", "No internet connection, or the download server could not be reached."),
                      (r"hash does not match", "The downloaded installer's checksum did not match the package's, so it was not run."),
                      (r"not enough (disk )?space|0x80070070", "Not enough disk space."),
                      (r"another installation is (already )?in progress|0x80070652", "Another installation is running; try again when it finishes."),
                      (r"No package found", "The package was not found in the winget source.")):
        if re.search(pat, out, re.I):
            return text
    last = [l for l in out.split("\n") if l.strip()][-3:]
    return "The installer failed" + (f" (exit code {code})" if code is not None else "") + (": " + " / ".join(last) if last else ".")


def _brief(info: dict) -> dict:
    return {k: info.get(k) for k in ("id", "name", "version", "publisher", "publisher_url", "homepage", "installer_url", "installer_host",
                                      "installer_type", "installer_sha256", "installer_from_vendor_domain", "vendor_domains", "remote_access", "license", "source")}


def _ps(a: str) -> str:
    return a if re.fullmatch(r"[A-Za-z0-9.+_:-]+", a) else "'" + a.replace("'", "''") + "'"


def validate_installer(path: str, expected_sha256: Optional[str] = None) -> dict:
    """A downloaded installer: its Authenticode signature (status and signer) and SHA256, compared if one is given."""
    p = Path(path or "")
    if not p.is_absolute() or not p.is_file():
        raise SoftwareError("not_found", "That installer file does not exist.")
    if p.suffix.lower() not in (".exe", ".msi", ".msix", ".appx", ".msixbundle"):
        raise SoftwareError("bad_type", "Only .exe, .msi and .msix installers are checked.")
    script = (f"$s = Get-AuthenticodeSignature -LiteralPath {_quote(str(p))}; $h = (Get-FileHash -Algorithm SHA256 -LiteralPath {_quote(str(p))}).Hash; "
              "@{status=[string]$s.Status; signer=[string]$s.SignerCertificate.Subject; sha256=$h} | ConvertTo-Json -Compress")
    r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script], capture_output=True, text=True, timeout=60,
                       encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    data = json.loads(r.stdout or "{}")
    hash_ok = None if not expected_sha256 else data.get("sha256", "").lower() == expected_sha256.lower()
    return {"ok": True, "signature": data.get("status"), "signer": data.get("signer"), "sha256": data.get("sha256"),
            "hash_matches": hash_ok, "trusted": data.get("status") == "Valid" and hash_ok is not False}


def _quote(s: str) -> str:
    return "'" + s.replace("'", "''") + "'"


# ---------------------------------------------------------------- Windows services

_SVC = re.compile(r"^[A-Za-z0-9_.\- ]{1,80}$")


def service_status(name: str) -> dict:
    if not _SVC.match(name or ""):
        raise SoftwareError("bad_args", "That is not a valid service name.")
    script = (f"$s = Get-CimInstance Win32_Service | Where-Object {{ $_.Name -eq {_quote(name)} -or $_.DisplayName -eq {_quote(name)} }} | Select-Object -First 3 "
              "Name, DisplayName, State, StartMode, PathName, ProcessId; $s | ConvertTo-Json -Compress")
    r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script], capture_output=True, text=True, timeout=60,
                       encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    data = json.loads(r.stdout or "null") if (r.stdout or "").strip() else None
    rows = [data] if isinstance(data, dict) else (data or [])
    if not rows:
        return {"ok": False, "code": "not_found", "error": f"No Windows service is called \"{name}\"."}
    for s in rows:
        s["critical"] = s.get("Name", "").lower() in CRITICAL_SERVICES
    return {"ok": True, "services": rows}


def service_action(name: str, action: str) -> dict:
    """Start / stop / restart one exact service. Needs administrator rights, so Windows asks (UAC) on the PC."""
    if action not in ("start", "stop", "restart"):
        raise SoftwareError("bad_args", "Unknown service action.")
    st = service_status(name)
    if not st["ok"]:
        return st
    if len(st["services"]) != 1:
        raise SoftwareError("ambiguous", "Several services match; use the exact service name.")
    svc = st["services"][0]["Name"]
    verb = {"start": "Start-Service", "stop": "Stop-Service", "restart": "Restart-Service"}[action]
    res = terminal.run_elevated("powershell", f"{verb} -Name {_quote(svc)} -ErrorAction Stop", timeout=180)
    after = service_status(svc)
    state = after["services"][0]["State"] if after.get("ok") else None
    want = {"start": "Running", "stop": "Stopped", "restart": "Running"}[action]
    return {"ok": bool(res.get("ok")) and state == want, "service": svc, "state": state, "verified": state == want, "elevation": res,
            **({} if res.get("ok") else {"code": res.get("code"), "error": res.get("error")})}


def system_profile() -> dict:
    """Return OS edition, build, architecture, free disk space, installed RAM, admin status."""
    import platform
    script = (
        "@{edition=(Get-CimInstance Win32_OperatingSystem).Caption; "
        "build=[System.Environment]::OSVersion.Version.ToString(); "
        "arch=$env:PROCESSOR_ARCHITECTURE; "
        "free_disk_gb=[math]::Round((Get-PSDrive -PSProvider FileSystem | Measure-Object Free -Sum).Sum / 1GB, 1); "
        "total_ram_gb=[math]::Round((Get-CimInstance Win32_PhysicalMemory | Measure-Object Capacity -Sum).Sum / 1GB, 1); "
        "is_admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)} "
        "| ConvertTo-Json -Compress"
    )
    r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script], capture_output=True, text=True, timeout=30,
                       encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    try:
        data = json.loads(r.stdout or "{}")
    except Exception:
        data = {}
    import psutil, os
    free_disk = data.get("free_disk_gb")
    if free_disk is None:
        try:
            free_disk = round(psutil.disk_usage(os.environ.get("SystemDrive", "C:") + "\\").free / (1024 ** 3), 1)
        except Exception:
            free_disk = 0.0

    total_ram = data.get("total_ram_gb")
    if total_ram is None:
        try:
            total_ram = round(psutil.virtual_memory().total / (1024 ** 3), 1)
        except Exception:
            total_ram = 0.0

    return {
        "ok": True,
        "os": data.get("edition") or (platform.system() + " " + platform.release()),
        "build": data.get("build") or platform.version(),
        "architecture": data.get("arch") or platform.machine(),
        "free_disk_gb": free_disk,
        "total_ram_gb": total_ram,
        "is_admin": bool(data.get("is_admin")),
    }


# ---------------------------------------------------------------- Phase 13: prepare, verify, install

import os
import tempfile
import time

from agent.services import software_catalog as catalog

_PROFILE: dict = {"at": 0.0, "data": None}
PROFILE_TTL = 15 * 60


def cached_profile(force: bool = False) -> dict:
    """The PC's profile (Windows edition and build, architecture, free space on the system drive, RAM, admin rights), collected once
    and kept for 15 minutes; free disk is read fresh each time because it changes with every install."""
    if force or not _PROFILE["data"] or time.time() - _PROFILE["at"] > PROFILE_TTL:
        _PROFILE["data"], _PROFILE["at"] = system_profile(), time.time()
    prof = dict(_PROFILE["data"])
    try:
        import psutil
        drive = os.environ.get("SystemDrive", "C:")
        prof["free_disk_gb"] = round(psutil.disk_usage(drive + "\\").free / 1024 ** 3, 1)
        prof["system_drive"] = drive
    except Exception:
        pass
    return prof


def choco_path() -> Optional[str]:
    return shutil.which("choco")


def choco_search(name: str) -> list:
    """Chocolatey packages that match, when Chocolatey is installed (the fallback for what winget does not have). Community-maintained:
    NeuroDesk only lists them; installing one is a separate, administrator-approved command the user sees in full."""
    exe = choco_path()
    if not exe or not re.fullmatch(r"[A-Za-z0-9 ._+-]{2,60}", name or ""):
        return []
    try:
        r = subprocess.run([exe, "search", name, "--limit-output", "--page-size", "5"], capture_output=True, text=True, timeout=60,
                           encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except (subprocess.TimeoutExpired, OSError):
        return []
    out = []
    for line in (r.stdout or "").splitlines():
        pid, _, ver = line.partition("|")
        if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]{1,80}", pid or ""):
            out.append({"id": pid, "version": ver.strip(), "command": f"choco install {pid} -y"})
    return out[:5]


def list_versions(pkg: str, source: str = "winget") -> list:
    code, out = _winget(["show", "--id", _valid_id(pkg), "--exact", "--source", source, "--versions", *_FLAGS])
    return catalog.parse_versions(out)


def installer_size(url: str) -> Optional[int]:
    """The installer's size from the publisher's server (HEAD, https only); None if the server does not say."""
    if not (url or "").lower().startswith("https://"):
        return None
    try:
        import requests
        r = requests.head(url, allow_redirects=True, timeout=8)
        n = int(r.headers.get("Content-Length") or 0)
        return n or None
    except Exception:
        return None


def prepare(name_or_id: str, version: Optional[str] = None, allow_prerelease: bool = False) -> dict:
    """Everything needed to ask the user, before anything is downloaded: which package (curated list first, then winget), which
    version, who published it, how big, whether this PC can run it, whether it is already installed (then update is offered).
    Returns {"ok", "candidates"} when the name is ambiguous."""
    cur = catalog.curated_for(name_or_id)
    if not cur and _ID.match(name_or_id or "") and "." in name_or_id and " " not in name_or_id:  # an exact package id (picked from a list)
        details(name_or_id)
        cur = catalog.curated_for(name_or_id)
        pkg_id, source = name_or_id, "winget"
    elif not cur:
        found = find(name_or_id)
        cands = found.get("candidates") or []
        if found.get("official_instructions"):
            return {**found, "curated": False}
        if not cands:  # not in winget: Chocolatey's community repository, if it is installed, only offered, never run from here
            return {**found, "curated": False, "chocolatey": choco_search(name_or_id)}
        if not (found.get("exact") and len(cands) == 1):
            return {**found, "curated": False}
        pkg_id, source = cands[0]["id"], "winget"
        cur = catalog.curated_for(pkg_id)
    else:
        pkg_id, source = cur["id"], cur.get("source", "winget")
    if source == "msstore":
        return _prepare_store(cur)
    info = details(pkg_id)
    versions = list_versions(pkg_id)
    chosen = catalog.pick_version(versions, version, allow_prerelease) if versions else info.get("version")
    if version and not chosen:
        return {"ok": False, "code": "no_such_version", "error": f"{info.get('name')} has no version {version}. Available: {', '.join(versions[:8])}."}
    if chosen and chosen != info.get("version") and versions:  # not the manifest winget showed by default: read that version's own manifest
        code, out = _winget(["show", "--id", pkg_id, "--exact", "--source", "winget", "--version", chosen, *_FLAGS])
        other = parse_show(out)
        if other.get("id"):
            info.update({k: v for k, v in other.items() if k.startswith("installer_") or k == "version"})
            info["installer_https"] = str(info.get("installer_url", "")).lower().startswith("https://")
            info["has_sha256"] = bool(info.get("installer_sha256"))
    profile = cached_profile()
    size = installer_size(info.get("installer_url", ""))
    check = catalog.compatibility(profile, info, size)
    installed = check_installed(pkg_id, info.get("name"))
    inst_version = ((installed.get("winget") or {}).get("version") or "").strip() or ((installed.get("apps") or [{}])[0].get("version") or "")
    skipped_pre = [v for v in versions[:6] if catalog.is_prerelease(v)] if not version else []
    return {"ok": True, "curated": bool(cur), "package": _brief(info), "version": chosen or info.get("version"), "available_versions": versions[:8],
            "skipped_prereleases": skipped_pre, "size_bytes": size, "compatibility": check, "profile": {k: profile.get(k) for k in ("os", "build", "architecture", "free_disk_gb", "is_admin")},
            "requires_admin": catalog.admin_hint(info.get("installer_type", "")), "installed": installed["installed"], "installed_version": inst_version or None,
            "update_available": bool(installed["installed"] and inst_version and chosen and inst_version != chosen),
            "official_url": (cur or {}).get("official_url"), "source": "winget"}


def _prepare_store(cur: dict) -> dict:
    code, out = _winget(["show", "--id", cur["id"], "--source", "msstore", *_FLAGS])
    info = parse_show(out)
    if not info.get("id"):
        raise SoftwareError("not_found", f"{cur['name']} was not found in the Microsoft Store source.")
    info.setdefault("name", cur["name"])
    profile = cached_profile()
    installed = check_installed(None, cur["name"])
    return {"ok": True, "curated": True, "package": {"id": cur["id"], "name": cur["name"], "publisher": info.get("publisher") or cur["publisher"], "version": None,
                                                     "source": "msstore", "installer_url": None, "installer_sha256": None, "remote_access": False,
                                                     "license": info.get("license")},
            "version": None, "available_versions": [], "skipped_prereleases": [], "size_bytes": None,
            "compatibility": catalog.compatibility(profile, {}, None), "profile": {k: profile.get(k) for k in ("os", "build", "architecture", "free_disk_gb", "is_admin")},
            "requires_admin": "no", "installed": installed["installed"], "installed_version": ((installed.get("apps") or [{}])[0].get("version")),
            "update_available": False, "official_url": cur["official_url"], "source": "msstore",
            "verification": "The Microsoft Store signs and checks this app; there is no separate installer file to hash."}


def download_and_verify(pkg: str, version: Optional[str], expected_sha256: Optional[str], publisher: str, curated: Optional[dict] = None,
                        on_output=None) -> dict:
    """Downloads the installer into a throw-away folder with winget and checks it BEFORE anything is run: its SHA-256 against the manifest's
    and its Authenticode signature (valid, and signed by the publisher). Nothing is installed here. Returns what was checked; the folder is
    removed afterwards."""
    pkg = _valid_id(pkg)
    folder = tempfile.mkdtemp(prefix="nd-sw-")
    try:
        args = ["download", "--id", pkg, "--exact", "--source", "winget", "--download-directory", folder, "--accept-package-agreements", *_FLAGS]
        if version:
            args += ["--version", version]
        res = terminal.run_once("powershell", "& winget " + " ".join(_ps(a) for a in args), timeout=1200, on_output=on_output)
        files = sorted([p for p in Path(folder).iterdir() if p.suffix.lower() in (".exe", ".msi", ".msix", ".appx", ".msixbundle", ".appxbundle")],
                       key=lambda p: p.stat().st_size, reverse=True)
        if not files:
            out = _clean(res.get("stdout", "") + "\n" + res.get("stderr", ""))
            return {"ok": False, "code": "download_failed", "error": _failure(out, res.get("exit_code")), "verified": False}
        return verify_installer_file(str(files[0]), expected_sha256, publisher, curated)
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def verify_installer_file(path: str, expected_sha256: Optional[str], publisher: str, curated: Optional[dict] = None) -> dict:
    """The decision on a downloaded installer: hash matches the manifest's, signature Valid, signer is the publisher. All three or no."""
    v = validate_installer(path, expected_sha256)
    reasons = []
    if expected_sha256 and v.get("hash_matches") is not True:
        reasons.append("its checksum does not match the one in the package's manifest")
    if not expected_sha256:
        reasons.append("the package's manifest has no checksum to compare")
    if v.get("signature") != "Valid":
        reasons.append(f"its digital signature is not valid ({v.get('signature') or 'unsigned'})")
    elif not catalog.signer_ok(v.get("signer") or "", publisher, curated):
        reasons.append(f"it is signed by \"{_cn(v.get('signer'))}\", not by {publisher}")
    return {"ok": not reasons, "verified": not reasons, "signature": v.get("signature"), "signer": _cn(v.get("signer")), "sha256": v.get("sha256"),
            "hash_matches": v.get("hash_matches"), "file": Path(path).name, **({} if not reasons else {"code": "verification_failed", "error": "NeuroDesk did not run the installer: " + "; ".join(reasons) + "."})}


def _cn(subject: Optional[str]) -> str:
    m = re.search(r"CN=(\"[^\"]+\"|[^,]+)", subject or "")
    return (m.group(1).strip('"') if m else (subject or "")).strip()


def install_verified(pkg: str, version: Optional[str] = None, upgrade: bool = False, scope: Optional[str] = None, on_output=None,
                     source: str = "winget") -> dict:
    """The full install: prepare facts -> block if this PC cannot run it -> download and verify (hash + signature publisher) -> winget
    install of that exact version -> check it is installed and report the version. Microsoft Store apps are installed from the
    Store source and checked by the Store."""
    cur = catalog.curated_for(pkg)
    if source == "msstore" or (cur and cur.get("source") == "msstore"):
        return _install_store(cur or {"id": pkg, "name": pkg}, on_output)
    prep = prepare(pkg, version)
    if not prep.get("ok") or not prep.get("package"):
        return {"ok": False, "code": prep.get("code") or "not_found", "error": prep.get("error") or prep.get("message") or "That package could not be prepared."}
    if not prep["compatibility"]["ok"]:
        return {"ok": False, "status": "incompatible", "code": "incompatible", "error": " ".join(prep["compatibility"]["blocking"]), "preparation": prep}
    info = prep["package"]
    if not str(info.get("installer_url", "")).lower().startswith("https://"):
        raise SoftwareError("untrusted_source", f"The installer address for {pkg} is not https, so NeuroDesk will not install it.")
    if prep["installed"] and not upgrade:
        return {"ok": True, "status": "already_installed", "package": info, "installed_version": prep.get("installed_version"), "preparation": prep}
    if on_output:
        on_output({"stdout": "Downloading the installer and checking it…", "stderr": ""})
    check = download_and_verify(info["id"], prep["version"], info.get("installer_sha256"), info.get("publisher") or "", cur, on_output)
    if not check.get("verified"):
        return {"ok": False, "status": "verification_failed", "code": check.get("code") or "verification_failed", "error": check.get("error"),
                "package": info, "verification_check": check, "preparation": prep}
    result = install(info["id"], scope=scope, upgrade=upgrade, on_output=on_output, version=prep["version"])
    result["download_check"] = check
    result["preparation"] = prep
    return result


def _install_store(cur: dict, on_output=None) -> dict:
    args = ["install", "--id", cur["id"], "--source", "msstore", "--silent", "--accept-package-agreements", *_FLAGS]
    res = terminal.run_once("powershell", "& winget " + " ".join(_ps(a) for a in args), timeout=1800, on_output=on_output)
    after = check_installed(None, cur["name"])
    out = _clean(res.get("stdout", "") + "\n" + res.get("stderr", ""))
    ok = bool(after["installed"])
    return {"ok": ok, "status": "installed_verified" if ok else "failed", "package": {"id": cur["id"], "name": cur["name"], "publisher": cur.get("publisher"), "source": "msstore"},
            "exit_code": res.get("exit_code"), "output_tail": out[-3000:], "verification": after,
            "download_check": {"verified": True, "via": "Microsoft Store"}, **({} if ok else {"code": "install_failed", "error": _failure(out, res.get("exit_code"))})}


def installed_version(name_or_id: str) -> dict:
    """"Which version do I have?" — from winget's installed list (by id) and the PC's app list (by name)."""
    cur = catalog.curated_for(name_or_id)
    pkg = cur["id"] if cur and cur.get("source") != "msstore" else (name_or_id if _ID.match(name_or_id or "") and "." in name_or_id else None)
    r = check_installed(pkg, (cur or {}).get("name") or name_or_id)
    wg = r.get("winget") or {}
    app = (r.get("apps") or [{}])[0]
    return {"ok": True, "installed": r["installed"], "name": (cur or {}).get("name") or wg.get("name") or app.get("name") or name_or_id,
            "version": wg.get("version") or app.get("version"), "available": wg.get("available"), "source": wg.get("source"),
            "update_available": bool(wg.get("available"))}


def upgradable() -> dict:
    """What winget can update: the table of installed packages with a newer version."""
    code, out = _winget(["upgrade", "--source", "winget", *_FLAGS], timeout=180)
    rows = parse_table(out)
    return {"ok": True, "count": len(rows), "packages": [{k: r.get(k) for k in ("name", "id", "version", "available")} for r in rows[:50]]}
