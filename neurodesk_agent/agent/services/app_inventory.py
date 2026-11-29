"""Applications on this PC: what is installed, what is running, and opening / controlling them.

WindowsApplicationDiscoveryService
    Installed apps come from two read-only Windows sources, merged:
      * the Start menu's app list (Get-StartApps): every app a user can start, desktop and packaged (Store) alike,
        each with its registered AppID; launching goes through the shell's own "shell:AppsFolder\\<AppID>" target,
        exactly like clicking it in Start.
      * the uninstall registry (HKLM 64-bit, HKLM 32-bit, HKCU): name, publisher, version, install date and folder.
    Nothing is scanned on disk; system components, updates and hotfixes are left out. No admin rights needed.

Running apps
    Visible top-level windows (EnumWindows), grouped by program; background processes without a window are not
    "apps". Each window keeps its own handle, so several windows of one app are never merged.

ApplicationLaunchService / ApplicationWindowManager
    Launch only an app from the last inventory (by its stable id, never a path from the network). Window actions only
    on a window that is currently a visible top-level window of the stated process. Every action is checked afterwards.
"""
import ctypes
import ctypes.wintypes as wt
import hashlib
import json
import os
import re
import subprocess
import time
from datetime import datetime
from pathlib import Path
from typing import Optional

try:
    import winreg
except ImportError:  # not Windows (tests on other systems)
    winreg = None

try:
    import psutil
except ImportError:
    psutil = None

_CACHE = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk" / "app_inventory.json"
_UNINSTALL = r"Software\Microsoft\Windows\CurrentVersion\Uninstall"
_DOC_TARGET = re.compile(r"\.(chm|txt|pdf|html?|url|rtf|md)$|^https?:|^mailto:", re.I)
_NOT_APPS = re.compile(r"\b(uninstall|uninstaller|readme|release notes|help|documentation|license|website|support)\b", re.I)
_UPDATE = re.compile(r"\b(KB\d{6,}|hotfix|security update|update for)\b", re.I)

# categories from explicit name / publisher mappings (no guessing beyond these)
CATEGORIES = [
    ("Development", r"visual studio|vs ?code|android studio|intellij|pycharm|webstorm|git\b|github|python|node\.?js|flutter|dart|docker|postman|"
                    r"antigravity|cursor|sublime|notepad\+\+|powershell|terminal|windows terminal|wsl|ubuntu|java|jdk|sdk|claude"),
    ("Browsers", r"chrome|edge|firefox|brave|opera|vivaldi|tor browser"),
    ("Communication", r"whatsapp|telegram|slack|teams|zoom|discord|skype|outlook|thunderbird|signal|messenger"),
    ("Productivity", r"word|excel|powerpoint|onenote|office|notepad|acrobat|pdf|notion|obsidian|calculator|libreoffice|wps"),
    ("Media & design", r"photoshop|illustrator|premiere|after effects|vlc|spotify|media player|photos|paint|gimp|figma|canva|obs|audacity|capcut|blender"),
    ("Remote & utilities", r"anydesk|teamviewer|7-zip|winrar|explorer|settings|control panel|task manager|snipping|ccleaner|vpn"),
]


class AppError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code, self.message = code, message


def _norm(name: str) -> str:
    n = re.sub(r"\(.*?\)|\b(x64|x86|64-bit|32-bit|version|v?\d+(\.\d+)+)\b", " ", (name or "").lower())
    return re.sub(r"[^a-z0-9]+", " ", n).strip()


def _id(*parts) -> str:
    return hashlib.sha1("|".join(parts).lower().encode("utf-8")).hexdigest()[:16]


def category_of(name: str, publisher: str = "") -> str:
    hay = f"{name} {publisher}".lower()
    for cat, rx in CATEGORIES:
        if re.search(rx, hay):
            return cat
    return "Other"


# ---------------------------------------------------------------- discovery sources

def _registry_entries() -> list:
    if winreg is None:
        return []
    views = [(winreg.HKEY_LOCAL_MACHINE, winreg.KEY_WOW64_64KEY, "machine", "64-bit"),
             (winreg.HKEY_LOCAL_MACHINE, winreg.KEY_WOW64_32KEY, "machine", "32-bit"),
             (winreg.HKEY_CURRENT_USER, 0, "user", "")]
    out, seen = [], set()
    for hive, view, scope, bits in views:
        try:
            root = winreg.OpenKey(hive, _UNINSTALL, 0, winreg.KEY_READ | view)
        except OSError:
            continue
        with root:
            for i in range(winreg.QueryInfoKey(root)[0]):
                try:
                    sub = winreg.EnumKey(root, i)
                    with winreg.OpenKey(root, sub) as k:
                        vals = {}
                        for j in range(winreg.QueryInfoKey(k)[1]):
                            n, v, _ = winreg.EnumValue(k, j)
                            vals[n] = v
                except OSError:
                    continue
                e = parse_registry_values(vals, scope, bits, sub)
                if e and (scope, sub) not in seen:
                    seen.add((scope, sub))
                    out.append(e)
    return out


def parse_registry_values(vals: dict, scope: str, bits: str, key: str) -> Optional[dict]:
    """One uninstall entry, or None when it is not a user-facing app (system component, update, no name)."""
    name = str(vals.get("DisplayName") or "").strip()
    if not name or vals.get("SystemComponent") == 1 or vals.get("ParentKeyName") or _UPDATE.search(name):
        return None
    if str(vals.get("ReleaseType") or "").lower() in ("update", "hotfix", "security update"):
        return None
    icon = str(vals.get("DisplayIcon") or "").split(",")[0].strip().strip('"')
    date = str(vals.get("InstallDate") or "")
    return {
        "name": name, "publisher": str(vals.get("Publisher") or "").strip() or None, "version": str(vals.get("DisplayVersion") or "").strip() or None,
        "install_date": f"{date[:4]}-{date[4:6]}-{date[6:8]}" if re.fullmatch(r"\d{8}", date) else None,
        "install_location": str(vals.get("InstallLocation") or "").strip().strip('"') or None,
        "exe": icon if icon.lower().endswith(".exe") else None, "scope": scope, "registry_view": bits or None, "registry_key": key,
    }


def _start_apps() -> list:
    """The Start menu's app list (desktop and packaged apps), from Windows itself."""
    try:
        out = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command",
                              "Get-StartApps | Select-Object Name, AppID | ConvertTo-Json -Compress"],
                             capture_output=True, text=True, timeout=60, encoding="utf-8", errors="replace").stdout
        data = json.loads(out or "[]")
    except (OSError, subprocess.TimeoutExpired, ValueError):
        return []
    return [data] if isinstance(data, dict) else data


def merge(start_apps: list, registry: list) -> list:
    """Start-menu apps are what can be opened; registry entries add publisher / version / folder. Entries with the
    same name but different install folders stay separate (two installs are two apps)."""
    by_name: dict = {}
    for r in registry:
        by_name.setdefault(_norm(r["name"]), []).append(r)
    apps, used = [], set()
    for s in start_apps:
        name, appid = str(s.get("Name") or "").strip(), str(s.get("AppID") or "").strip()
        if not name or not appid or _DOC_TARGET.search(appid) or _NOT_APPS.search(name):
            continue
        packaged = "!" in appid
        reg = None
        cands = by_name.get(_norm(name)) or []
        if not cands:  # "Visual Studio Code" (start) vs "Microsoft Visual Studio Code (User)" (registry)
            cands = [r for k, rs in by_name.items() if k and (_norm(name) in k or k in _norm(name)) for r in rs]
        if len(cands) == 1 or (cands and len({c.get("install_location") for c in cands}) == 1):
            reg = cands[0]
        elif cands:
            exe_hint = appid.lower()
            reg = next((c for c in cands if c.get("install_location") and c["install_location"].lower() in exe_hint), None)
        if reg:
            used.add(id(reg))
        apps.append(_entry(name, reg, appid=appid, kind="packaged" if packaged else "desktop", source="start_menu" + ("+registry" if reg else "")))
    for r in registry:
        if id(r) in used:
            continue
        apps.append(_entry(r["name"], r, appid=None, kind="desktop", source="registry"))
    # same display name, different apps: say so instead of merging
    counts: dict = {}
    for a in apps:
        counts[a["name"].lower()] = counts.get(a["name"].lower(), 0) + 1
    for a in apps:
        a["duplicate_name"] = counts[a["name"].lower()] > 1
    return sorted(apps, key=lambda a: a["name"].lower())


def _entry(name: str, reg: Optional[dict], appid: Optional[str], kind: str, source: str) -> dict:
    reg = reg or {}
    exe = reg.get("exe") if reg.get("exe") and Path(reg["exe"]).suffix.lower() == ".exe" else None
    if not exe and appid and re.search(r"\.exe$", appid, re.I) and re.match(r"^[a-z]:\\", appid, re.I):
        exe = appid
    launch = {"kind": "shell_appsfolder", "target": appid} if appid else ({"kind": "exe", "target": exe} if exe and Path(exe).exists() else None)
    app_id = _id("start", appid) if appid else _id("reg", reg.get("scope", ""), reg.get("registry_key", ""), name)
    limitations = []
    if not launch:
        limitations.append("No registered way to open it was found (not in the Start menu).")
    limitations.append("Inside-app automation only through NeuroDesk's own tools (terminal, browser, files, coding apps).")
    return {
        "app_id": app_id, "name": name, "publisher": reg.get("publisher"), "version": reg.get("version"), "install_date": reg.get("install_date"),
        "install_location": reg.get("install_location"), "exe": exe, "type": kind, "scope": reg.get("scope") or ("user" if kind == "packaged" else None),
        "source": source, "category": category_of(name, reg.get("publisher") or ""), "launch": launch, "icon": None,
        "capabilities": {"launch": bool(launch), "windows": True, "automation": adapter_for(name) is not None},
        "adapter": adapter_for(name), "limitations": limitations,
    }


# Apps NeuroDesk can do more with than open / arrange windows, and through which existing tool
ADAPTERS = [
    (r"visual studio code|vs ?code", "vscode", "Open a folder in it (its own command line); run project commands through NeuroDesk's terminal."),
    (r"google chrome|microsoft edge|brave", "browser", "Tabs, pages and search through the NeuroDesk Browser Agent extension."),
    (r"android studio", "android_studio", "Open a project folder in it."),
    (r"^notepad$|windows notepad", "notepad", "Open it; typing goes through the NeuroDesk desktop's keyboard control."),
    (r"file explorer|^explorer$", "explorer", "Folders and files through NeuroDesk File Management."),
    (r"powershell|windows terminal|command prompt", "terminal", "Commands through NeuroDesk's terminal (with approval)."),
    (r"\bgit\b", "git", "Version checks and git commands through NeuroDesk's terminal."),
    (r"claude|antigravity", "dev_app", "Coding tasks through NeuroDesk's coding-app support."),
]


def adapter_for(name: str) -> Optional[dict]:
    for rx, key, what in ADAPTERS:
        if re.search(rx, name, re.I):
            return {"key": key, "description": what}
    return None


def get_installed_applications() -> dict:
    t0 = time.time()
    reg = _registry_entries()
    start = _start_apps()
    apps = merge(start, reg)
    result = {"ok": True, "applications": apps, "count": len(apps), "discovered_at": datetime.utcnow().isoformat() + "Z",
              "sources": {"start_menu": len(start), "registry": len(reg)}, "seconds": round(time.time() - t0, 1)}
    if not start:
        result["warning"] = "The Start menu list could not be read, so only the uninstall registry was used (fewer apps can be opened)."
    try:
        _CACHE.parent.mkdir(parents=True, exist_ok=True)
        _CACHE.write_text(json.dumps(apps), encoding="utf-8")
    except OSError:
        pass
    return result


def _cached() -> list:
    try:
        return json.loads(_CACHE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []


# ---------------------------------------------------------------- windows (user32)

_user32 = ctypes.windll.user32 if os.name == "nt" else None
_dwm = ctypes.windll.dwmapi if os.name == "nt" else None
GWL_EXSTYLE, WS_EX_TOOLWINDOW, GW_OWNER, WM_CLOSE = -20, 0x80, 4, 0x0010
SW = {"minimize": 6, "maximize": 3, "restore": 9}


def _title(hwnd) -> str:
    n = _user32.GetWindowTextLengthW(hwnd)
    buf = ctypes.create_unicode_buffer(n + 1)
    _user32.GetWindowTextW(hwnd, buf, n + 1)
    return buf.value


def _pid(hwnd) -> int:
    pid = wt.DWORD()
    _user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return pid.value


def _cloaked(hwnd) -> bool:
    val = ctypes.c_int(0)
    try:
        _dwm.DwmGetWindowAttribute(wt.HWND(hwnd), 14, ctypes.byref(val), ctypes.sizeof(val))
    except OSError:
        return False
    return val.value != 0


def _state(hwnd) -> str:
    return "minimized" if _user32.IsIconic(hwnd) else "maximized" if _user32.IsZoomed(hwnd) else "normal"


def app_windows() -> list:
    """Visible top-level app windows (not tool windows, hidden or cloaked ones)."""
    if _user32 is None:
        return []
    found = []
    fg = _user32.GetForegroundWindow()

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(hwnd, _):
        if not _user32.IsWindowVisible(hwnd) or _user32.GetWindow(hwnd, GW_OWNER):
            return True
        if _user32.GetWindowLongW(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW or _cloaked(hwnd):
            return True
        title = _title(hwnd)
        if not title or title in ("Program Manager",):
            return True
        found.append({"hwnd": int(hwnd), "title": title, "pid": _pid(hwnd), "state": _state(hwnd), "active": int(hwnd) == int(fg or 0)})
        return True

    _user32.EnumWindows(cb, 0)
    return found


def _exe_of(pid: int) -> Optional[str]:
    if psutil is None:
        return None
    try:
        return psutil.Process(pid).exe()
    except (psutil.Error, OSError):
        return None


def match_installed(exe: Optional[str], apps: list) -> Optional[dict]:
    if not exe:
        return None
    low = exe.lower()
    best = None
    for a in apps:
        if a.get("exe") and a["exe"].lower() == low:
            return a
        loc = (a.get("install_location") or "").lower().rstrip("\\")
        if loc and len(loc) > 3 and low.startswith(loc + "\\") and (best is None or len(loc) > len((best.get("install_location") or ""))):
            best = a
        target = ((a.get("launch") or {}).get("target") or "").lower()
        if a.get("type") == "packaged" and "!" in target and "_" in target.split("!")[0]:
            # a Store app runs from ...\WindowsApps\<Name>_<version>_<arch>__<publisher id>\...
            pkg, pub = target.split("!")[0].rsplit("_", 1)
            if f"\\windowsapps\\{pkg}_" in low and f"__{pub}\\" in low:
                return a
        if best is None and target.endswith(".exe") and target.split("\\")[-1] == low.split("\\")[-1]:
            best = a
    return best


def get_running_applications() -> dict:
    """Apps with visible windows, grouped by program; each window listed separately."""
    apps = _cached()
    groups: dict = {}
    for w in app_windows():
        exe = _exe_of(w["pid"])
        key = (exe or f"pid:{w['pid']}").lower()
        g = groups.get(key)
        if g is None:
            inst = match_installed(exe, apps)
            name = inst["name"] if inst else (Path(exe).stem if exe else w["title"])
            g = groups[key] = {"name": name, "exe": exe, "app_id": inst["app_id"] if inst else None, "installed_match": bool(inst),
                               "category": inst["category"] if inst else category_of(name), "windows": [], "pids": set()}
        g["windows"].append(w)
        g["pids"].add(w["pid"])
    running = []
    for g in groups.values():
        g["pids"] = sorted(g["pids"])
        g["window_count"] = len(g["windows"])
        g["active"] = any(w["active"] for w in g["windows"])
        running.append(g)
    running.sort(key=lambda g: (not g["active"], g["name"].lower()))
    return {"ok": True, "running": running, "observed_at": datetime.utcnow().isoformat() + "Z", "session": session_state()}


def session_state() -> dict:
    """Whether this process can see and arrange the user's windows (a service in session 0 cannot)."""
    if os.name != "nt":
        return {"interactive": False, "reason": "not Windows"}
    sid = wt.DWORD()
    ctypes.windll.kernel32.ProcessIdToSessionId(os.getpid(), ctypes.byref(sid))
    if sid.value == 0:
        return {"interactive": False, "reason": "The agent runs as a Windows service without a desktop; window control needs the agent in the signed-in session."}
    locked = _user32.GetForegroundWindow() == 0
    return {"interactive": True, "locked": bool(locked), **({"reason": "The PC looks locked; windows can be listed but not brought forward."} if locked else {})}


# ---------------------------------------------------------------- actions

def _find_app(app_id: str) -> dict:
    if not re.fullmatch(r"[0-9a-f]{16}", app_id or ""):
        raise AppError("bad_args", "Unknown application id.")
    app = next((a for a in _cached() if a["app_id"] == app_id), None)
    if app is None:
        app = next((a for a in get_installed_applications()["applications"] if a["app_id"] == app_id), None)
    if app is None:
        raise AppError("not_installed", "That app is not installed on this PC any more (refresh the list).")
    return app


def _windows_of(app: dict) -> list:
    groups = [g for g in get_running_applications()["running"] if g.get("app_id") == app["app_id"]]
    if groups or (app.get("launch") or {}).get("kind") != "shell_appsfolder":
        return groups
    # A Store app (Calculator, Settings, Photos...) runs inside Windows' ApplicationFrameHost, so its window is not tied to the app by
    # program. Without this a launched Calculator was "not found", never brought to the front, and "already open" was never noticed.
    want = _norm(app.get("name") or "")
    wins = [w for w in app_windows() if want and _norm(w["title"]).split(" ")[:len(want.split())] == want.split()]
    if not wins:
        return []
    return [{"app_id": app["app_id"], "name": app.get("name"), "windows": wins, "window_count": len(wins), "active": False}]


def bring_to_front(hwnd: int) -> bool:
    """Puts a window on top of everything and gives it the keyboard focus, even when Windows' focus-stealing rules would
    normally only flash its taskbar button: restore if minimised, tap Alt (unlocks SetForegroundWindow), attach to the
    foreground thread, pop it topmost then back to normal (so it stays above but is not pinned). Returns whether it is
    now the foreground window."""
    if _user32 is None or not hwnd or not _user32.IsWindow(hwnd):
        return False
    try:
        u, k = ctypes.WinDLL("user32", use_last_error=True), ctypes.WinDLL("kernel32")
        u.SetWindowPos.argtypes = [wt.HWND, wt.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wt.UINT]
        u.SetForegroundWindow.argtypes = [wt.HWND]
        u.BringWindowToTop.argtypes = [wt.HWND]
        u.ShowWindow.argtypes = [wt.HWND, ctypes.c_int]
        u.GetForegroundWindow.restype = wt.HWND
        u.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.c_void_p]
        h = wt.HWND(hwnd)
        if u.IsIconic(h):
            u.ShowWindow(h, SW["restore"])
        fg = u.GetForegroundWindow()
        if int(fg or 0) == int(hwnd):
            return True  # already there: an extra Alt tap would only open its menu bar
        fg_thread = u.GetWindowThreadProcessId(fg, None) if fg else 0
        me = k.GetCurrentThreadId()
        attached = bool(fg_thread and fg_thread != me and u.AttachThreadInput(me, fg_thread, True))
        try:
            u.keybd_event(0x12, 0, 0, 0)  # Alt down/up: Windows then allows this process to take the foreground
            u.keybd_event(0x12, 0, 2, 0)
            flags = 0x1 | 0x2 | 0x40  # NOMOVE | NOSIZE | SHOWWINDOW
            u.SetWindowPos(h, wt.HWND(-1), 0, 0, 0, 0, flags)  # topmost: above everything
            u.SetWindowPos(h, wt.HWND(-2), 0, 0, 0, 0, flags)  # back to a normal window, still on top of the others
            u.BringWindowToTop(h)
            u.SetForegroundWindow(h)
        finally:
            if attached:
                u.AttachThreadInput(me, fg_thread, False)
        time.sleep(0.25)
        return int(u.GetForegroundWindow() or 0) == int(hwnd)
    except Exception:
        return False


def _front_app(app: dict, wins: list = None) -> None:
    """Brings the app's newest window to the front (called after every launch)."""
    try:
        groups = wins if wins is not None else _windows_of(app)
        hs = [w["hwnd"] for g in groups for w in g.get("windows", [])]
        if hs:
            bring_to_front(hs[-1])
    except Exception:
        pass


def launch(app_id: str, new_instance: bool = False, wait_s: float = 15.0) -> dict:
    app = _find_app(app_id)
    if not app.get("launch"):
        raise AppError("no_launch_target", f"{app['name']} has no registered way to be opened (it is not in the Start menu).")
    already = _windows_of(app)
    if already and not new_instance:
        _front_app(app, already)  # it is open already: bring it to the top of the screen
        return {"ok": True, "already_running": True, "verified": True, "app": _brief(app), "running": already,
                "message": f"{app['name']} is already open; it is in front now."}
    before = {w["hwnd"] for w in app_windows()}
    lk = app["launch"]
    try:
        if lk["kind"] == "shell_appsfolder":
            subprocess.Popen(["explorer.exe", f"shell:AppsFolder\\{lk['target']}"], close_fds=True)
        else:
            subprocess.Popen([lk["target"]], close_fds=True, cwd=str(Path(lk["target"]).parent))
    except OSError as exc:
        raise AppError("launch_failed", f"Windows could not start {app['name']}: {exc}")
    return _await_window(app, before, wait_s)


def _await_window(app: dict, before: set, wait_s: float) -> dict:
    end = time.time() + wait_s
    while time.time() < end:
        time.sleep(0.7)
        mine = _windows_of(app)
        new = [w for g in mine for w in g["windows"] if w["hwnd"] not in before]
        if new:
            time.sleep(0.6)  # let the window finish drawing, then put it on top of everything
            front = bring_to_front(new[0]["hwnd"])
            return {"ok": True, "verified": True, "app": _brief(app), "window": new[0], "running": mine, "in_front": front}
    mine = _windows_of(app)
    if mine:
        _front_app(app, mine)
        return {"ok": True, "verified": True, "app": _brief(app), "running": mine, "note": "It opened in a window that was already there."}
    return {"ok": True, "verified": False, "app": _brief(app),
            "message": f"Asked Windows to open {app['name']}, but no window of it appeared within {int(wait_s)} seconds (it may be starting slowly, "
                       "open in the tray, or have failed)."}


def open_with(app_id: str, path: str) -> dict:
    """Open a folder or file in an app that supports it (VS Code: its own command line)."""
    app = _find_app(app_id)
    p = Path(path or "")
    if not p.is_absolute() or not p.exists():
        raise AppError("not_found", f"{path} does not exist on this PC.")
    if (app.get("adapter") or {}).get("key") != "vscode":
        raise AppError("unsupported", f"Opening a file or folder in {app['name']} is not supported yet; it can be opened on its own.")
    code = None
    for base in filter(None, [app.get("install_location"), str(Path(app["exe"]).parent) if app.get("exe") else None]):
        c = Path(base) / "bin" / "code.cmd"
        if c.exists():
            code = c
            break
    if code is None:
        raise AppError("no_launch_target", "VS Code's command line (bin\\code.cmd) was not found in its install folder.")
    before = {w["hwnd"] for w in app_windows()}
    subprocess.Popen(["cmd.exe", "/c", str(code), str(p)], close_fds=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    end = time.time() + 20
    name = p.name.lower()
    while time.time() < end:
        time.sleep(0.8)
        for g in _windows_of(app):
            for w in g["windows"]:
                if name in w["title"].lower():
                    return {"ok": True, "verified": True, "app": _brief(app), "window": w, "path": str(p)}
    return {"ok": True, "verified": False, "app": _brief(app), "path": str(p),
            "message": f"Asked VS Code to open {p}, but no VS Code window showing \"{p.name}\" appeared within 20 seconds."}


def window_action(hwnd: int, pid: int, action: str) -> dict:
    if action not in ("focus", "minimize", "maximize", "restore", "close"):
        raise AppError("bad_args", "Unknown window action.")
    w = next((x for x in app_windows() if x["hwnd"] == hwnd), None)
    if w is None or (pid and w["pid"] != pid):
        raise AppError("no_window", "That window is not open any more (refresh the running apps).")
    if not pid and w:
        pid = w["pid"]
    s = session_state()
    if not s.get("interactive"):
        raise AppError("no_desktop", s.get("reason") or "No desktop session.")
    if action == "close":
        _user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)  # the app's own close: it can still ask to save
        end = time.time() + 6
        while time.time() < end:
            time.sleep(0.4)
            if not _user32.IsWindow(hwnd) or not _user32.IsWindowVisible(hwnd):
                return {"ok": True, "verified": True, "closed": w}
        return {"ok": True, "verified": False, "window": {**w, "state": _state(hwnd)},
                "message": "The window is still open — it may be asking to save. Answer it on the PC; NeuroDesk does not discard unsaved work."}
    if action == "focus":
        bring_to_front(hwnd)
        ok = int(_user32.GetForegroundWindow() or 0) == hwnd
        return {"ok": True, "verified": ok, "window": {**w, "state": _state(hwnd), "active": ok},
                **({} if ok else {"message": "Windows did not let the window come to the front (it only allows that in some cases); it was restored."})}
    _user32.ShowWindow(hwnd, SW[action])
    time.sleep(0.4)
    want = {"minimize": "minimized", "maximize": "maximized", "restore": "normal"}[action]
    now = _state(hwnd)
    return {"ok": now == want, "verified": now == want, "window": {**w, "state": now},
            **({} if now == want else {"code": "not_applied", "error": f"The window is {now}, not {want}."})}




def window_list() -> list:
    """Return all visible top-level windows with title, process name, PID, HWND, and state."""
    windows = []
    fg = _user32.GetForegroundWindow() if _user32 else 0
    for w in app_windows():
        exe = _exe_of(w["pid"])
        windows.append({
            "hwnd": w["hwnd"],
            "pid": w["pid"],
            "title": w["title"],
            "process": Path(exe).name if exe else "",
            "exe": exe or "",
            "state": w["state"],
            "active": w["hwnd"] == fg,
        })
    return windows


def window_snap(hwnd: int, position: str) -> dict:
    """Snap a window to left, right, top, bottom, or restore/maximize in its work area."""
    if _user32 is None:
        raise AppError("no_desktop", "Not Windows.")
    if not _user32.IsWindow(hwnd):
        raise AppError("no_window", "Window handle is no longer valid.")

    if _user32.IsIconic(hwnd) or _user32.IsZoomed(hwnd):
        _user32.ShowWindow(hwnd, SW["restore"])
        time.sleep(0.1)

    MONITOR_DEFAULTTONEAREST = 2
    hmon = _user32.MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST)

    class RECT(ctypes.Structure):
        _fields_ = [("left", ctypes.c_long), ("top", ctypes.c_long),
                    ("right", ctypes.c_long), ("bottom", ctypes.c_long)]

    class MONITORINFO(ctypes.Structure):
        _fields_ = [("cbSize", wt.DWORD), ("rcMonitor", RECT), ("rcWork", RECT), ("dwFlags", wt.DWORD)]

    mi = MONITORINFO()
    mi.cbSize = ctypes.sizeof(MONITORINFO)
    if not _user32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
        raise AppError("monitor_error", "Could not retrieve monitor information.")

    rc = mi.rcWork
    work_w = rc.right - rc.left
    work_h = rc.bottom - rc.top

    pos = (position or "").lower()
    if pos == "left":
        x, y, w, h = rc.left, rc.top, work_w // 2, work_h
    elif pos == "right":
        x, y, w, h = rc.left + (work_w // 2), rc.top, work_w - (work_w // 2), work_h
    elif pos == "top":
        x, y, w, h = rc.left, rc.top, work_w, work_h // 2
    elif pos == "bottom":
        x, y, w, h = rc.left, rc.top + (work_h // 2), work_w, work_h - (work_h // 2)
    elif pos in ("maximize", "max", "full"):
        _user32.ShowWindow(hwnd, SW["maximize"])
        return {"ok": True, "hwnd": hwnd, "position": "maximize", "verified": True}
    elif pos in ("restore", "normal"):
        _user32.ShowWindow(hwnd, SW["restore"])
        return {"ok": True, "hwnd": hwnd, "position": "restore", "verified": True}
    else:
        raise AppError("bad_args", f"Unsupported snap position '{position}'. Use left, right, top, bottom, maximize, restore.")

    SWP_NOZORDER = 0x0004
    SWP_SHOWWINDOW = 0x0040
    ok = _user32.SetWindowPos(hwnd, 0, x, y, w, h, SWP_NOZORDER | SWP_SHOWWINDOW)
    return {"ok": bool(ok), "hwnd": hwnd, "position": pos, "rect": {"x": x, "y": y, "width": w, "height": h}, "verified": bool(ok)}


def app_kill(pid: int, name: Optional[str] = None) -> dict:
    """Kill an application process by PID (dangerous action requiring user approval)."""
    if psutil is None:
        raise AppError("no_psutil", "Process management not available.")
    try:
        proc = psutil.Process(pid)
        proc_name = proc.name()
        if name and name.lower() not in proc_name.lower():
            raise AppError("bad_args", f"PID {pid} is '{proc_name}', which does not match requested name '{name}'.")
        proc.kill()
        proc.wait(timeout=3)
        return {"ok": True, "pid": pid, "name": proc_name, "killed": True, "verified": True}
    except psutil.NoSuchProcess:
        return {"ok": True, "pid": pid, "message": "Process already terminated."}
    except psutil.AccessDenied:
        raise AppError("access_denied", f"Permission denied terminating process PID {pid}.")
    except Exception as exc:
        raise AppError("kill_failed", str(exc))


def _brief(app: dict) -> dict:
    return {k: app.get(k) for k in ("app_id", "name", "version", "publisher")}


def run(op: str, args: dict) -> dict:
    try:
        if op == "installed":
            return get_installed_applications()
        if op == "running":
            return get_running_applications()
        if op == "launch":
            return launch(str(args.get("app_id") or ""), bool(args.get("new_instance")))
        if op == "open_with":
            return open_with(str(args.get("app_id") or ""), str(args.get("path") or ""))
        if op == "window":
            return window_action(int(args.get("hwnd") or 0), int(args.get("pid") or 0), str(args.get("action") or ""))
        if op == "window_list":
            return {"ok": True, "windows": window_list()}
        if op == "window_snap":
            return window_snap(int(args.get("hwnd") or 0), str(args.get("position") or "left"))
        if op == "app_kill":
            return app_kill(int(args.get("pid") or 0), str(args.get("name") or "") if args.get("name") else None)
    except AppError as exc:
        return {"ok": False, "code": exc.code, "error": exc.message}
    except (TypeError, ValueError):
        return {"ok": False, "code": "bad_args", "error": "Invalid arguments."}
    return {"ok": False, "code": "bad_args", "error": "Unknown operation."}
