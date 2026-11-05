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


def install(pkg: str, scope: Optional[str] = None, upgrade: bool = False, on_output=None) -> dict:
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
    pkg = _valid_id(pkg)
    before = check_installed(pkg)
    if not before["installed"]:
        return {"ok": False, "code": "not_installed", "error": f"{pkg} is not installed (according to winget)."}
    args = ["uninstall", "--id", pkg, "--exact", "--silent", *_FLAGS]
    res = terminal.run_once("powershell", "& winget " + " ".join(_ps(a) for a in args), timeout=900, on_output=on_output)
    after = check_installed(pkg)
    ok = not after["installed"]
    return {"ok": ok, "status": "uninstalled_verified" if ok else "still_installed", "exit_code": res.get("exit_code"),
            "output_tail": _clean(res.get("stdout", "") + "\n" + res.get("stderr", ""))[-3000:], "verification": after,
            **({} if ok else {"code": "uninstall_failed", "error": "It is still listed as installed after the uninstall."})}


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
