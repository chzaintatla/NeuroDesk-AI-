"""BrowserDiscoveryService and BrowserProfileDiscoveryService.

Browsers: found by their installed executable, and "running" by their process. Profiles: read from each browser's
own profile list (Chrome / Edge / Brave "Local State", Firefox "profiles.ini") — names, folders, and the account the
browser itself says it is signed in to. Nothing else is read: no cookies, history, passwords or storage.

Which profiles NeuroDesk can actually drive: those with the NeuroDesk Browser Agent extension connected. A connected
extension reports the account its profile is signed in to (as the browser tells it), which is how it is matched to a
profile here; if it cannot be matched, it is listed on its own with the name the user gave it.
"""
import configparser
import json
import os
import subprocess
from pathlib import Path
from typing import Optional

_LOCAL = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local")
_ROAMING = Path(os.environ.get("APPDATA") or Path.home() / "AppData" / "Roaming")
_PF = Path(os.environ.get("ProgramFiles") or r"C:\Program Files")
_PF86 = Path(os.environ.get("ProgramFiles(x86)") or r"C:\Program Files (x86)")

BROWSERS = {
    "chrome": {"name": "Google Chrome", "process": "chrome.exe", "adapter": "extension",
               "exe": [_PF / "Google/Chrome/Application/chrome.exe", _PF86 / "Google/Chrome/Application/chrome.exe", _LOCAL / "Google/Chrome/Application/chrome.exe"],
               "user_data": _LOCAL / "Google/Chrome/User Data"},
    "edge": {"name": "Microsoft Edge", "process": "msedge.exe", "adapter": "extension",
             "exe": [_PF86 / "Microsoft/Edge/Application/msedge.exe", _PF / "Microsoft/Edge/Application/msedge.exe"],
             "user_data": _LOCAL / "Microsoft/Edge/User Data"},
    "brave": {"name": "Brave", "process": "brave.exe", "adapter": "extension",
              "exe": [_PF / "BraveSoftware/Brave-Browser/Application/brave.exe", _LOCAL / "BraveSoftware/Brave-Browser/Application/brave.exe"],
              "user_data": _LOCAL / "BraveSoftware/Brave-Browser/User Data"},
    "firefox": {"name": "Mozilla Firefox", "process": "firefox.exe", "adapter": None,
                "exe": [_PF / "Mozilla Firefox/firefox.exe", _PF86 / "Mozilla Firefox/firefox.exe"],
                "user_data": _ROAMING / "Mozilla/Firefox"},
}
CAPABILITIES = ["tabs", "navigate", "back_forward", "page_snapshot", "click", "type", "select", "scroll", "extract", "search",
                "media", "screenshot", "gmail"]


def _running() -> set:
    try:
        out = subprocess.run(["tasklist", "/fo", "csv", "/nh"], capture_output=True, text=True, timeout=15).stdout
    except (OSError, subprocess.TimeoutExpired):
        return set()
    return {line.split('","')[0].strip('"').lower() for line in out.splitlines() if line.strip()}


def _chromium_profiles(user_data: Path) -> list:
    try:
        state = json.loads((user_data / "Local State").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    cache = (state.get("profile") or {}).get("info_cache") or {}
    out = []
    for folder, info in cache.items():
        email = (info.get("user_name") or "").strip()
        out.append({"id": folder, "name": info.get("name") or folder, "email": email or None,
                    "identity": "browser sign-in" if email else None, "last_used": folder == (state.get("profile") or {}).get("last_used")})
    return sorted(out, key=lambda p: (not p["last_used"], p["name"].lower()))


def _firefox_profiles(root: Path) -> list:
    ini = root / "profiles.ini"
    if not ini.exists():
        return []
    cfg = configparser.ConfigParser(strict=False, interpolation=None)
    try:
        cfg.read(ini, encoding="utf-8")
    except configparser.Error:
        return []
    # The profile Firefox itself starts with is named by its [Install...] section; "Default=1" on a profile is an older, often
    # stale flag (so "default" and "default-release" both used to look like the default one).
    main = next((cfg[s].get("Default") for s in cfg.sections() if s.lower().startswith("install") and cfg[s].get("Default")), None)
    out = []
    for s in cfg.sections():
        if not s.lower().startswith("profile"):
            continue
        path = cfg[s].get("Path", s)
        is_main = path == main if main else cfg[s].get("Default") == "1"
        out.append({"id": path, "name": cfg[s].get("Name", s), "email": None, "identity": None, "last_used": is_main})
    return sorted(out, key=lambda p: (not p["last_used"], p["name"].lower()))


def discover(connections: list) -> dict:
    """Every installed browser with its profiles, and which profiles have the extension connected (automatable).
    `connections` are the extension connections from the bridge: {install_id, browser, profile_label, profile_email}."""
    running = _running()
    browsers = []
    for key, b in BROWSERS.items():
        exe = next((str(p) for p in b["exe"] if p.exists()), None)
        if not exe:
            continue
        profiles = _firefox_profiles(b["user_data"]) if key == "firefox" else _chromium_profiles(b["user_data"])
        brand = {"chrome": "Chrome", "edge": "Edge", "brave": "Brave"}.get(key)
        mine = [c for c in connections if brand and c.get("browser") == brand]
        unmatched = list(mine)
        for p in profiles:
            match = next((c for c in mine if p["email"] and (c.get("profile_email") or "").lower() == p["email"].lower()), None)
            if match is None and len(profiles) == 1 and len(mine) == 1:
                match = mine[0]  # one profile and one connection: they are the same
            p["connected"] = match is not None
            p["install_id"] = match["install_id"] if match else None
            p["label"] = match.get("profile_label") if match else None
            if match in unmatched:
                unmatched.remove(match)
        for c in unmatched:  # connected, but the browser did not say which profile (not signed in to the browser)
            profiles.append({"id": None, "name": c.get("profile_label") or "Connected profile", "email": c.get("profile_email") or None,
                             "identity": "browser sign-in" if c.get("profile_email") else None, "last_used": False,
                             "connected": True, "install_id": c["install_id"], "label": c.get("profile_label")})
        connected = any(p["connected"] for p in profiles)
        browsers.append({
            "key": key, "name": b["name"], "exe": exe, "running": b["process"] in running, "profiles": profiles,
            "connected": connected, "can_automate": bool(b["adapter"]) and connected,
            "capabilities": CAPABILITIES if b["adapter"] else [],
            "limitation": None if b["adapter"] and connected else (
                "Firefox is not supported for automation yet (no NeuroDesk add-on for Firefox)." if not b["adapter"] else
                "Install the NeuroDesk Browser Agent extension in a profile (desktop app: Settings → Browser email) to automate it."),
        })
    return {"ok": True, "browsers": browsers}


def launch(key: str, profile_id: Optional[str], url: Optional[str] = None) -> dict:
    """Opens a browser in one of its profiles (argument list, no shell); the extension in it then connects by itself."""
    b = BROWSERS.get(key)
    if not b:
        return {"ok": False, "code": "unknown_browser", "error": "Unknown browser."}
    exe = next((str(p) for p in b["exe"] if p.exists()), None)
    if not exe:
        return {"ok": False, "code": "not_installed", "error": f"{b['name']} is not installed on this PC."}
    args = [exe]
    if profile_id and key == "firefox":
        # Firefox opens a profile by its NAME: only one this PC really lists is accepted. -no-remote lets it start next to a Firefox
        # that is already running another profile (without it the running one would just open a window and ignore -P).
        found = next((p for p in _firefox_profiles(b["user_data"]) if p["id"] == profile_id), None)
        if not found or found["name"].startswith("-"):
            return {"ok": False, "code": "bad_profile", "error": "That Firefox profile was not found on this PC."}
        args += ["-no-remote", "-P", found["name"]]
    elif profile_id:
        if not all(ch.isalnum() or ch in " _-" for ch in profile_id):
            return {"ok": False, "code": "bad_profile", "error": "That profile cannot be opened this way."}
        args.append(f"--profile-directory={profile_id}")
    if url:
        if not url.lower().startswith(("http://", "https://")):
            return {"ok": False, "code": "bad_url", "error": "Only web addresses can be opened."}
        args.append(url)
    if key != "firefox":
        args.insert(1, "--start-maximized")  # a new window opens full size, not at the small size that profile last had
    before = _window_handles()
    subprocess.Popen(args, close_fds=True)
    _maximize_new_window(before, b["name"].split()[-1])
    return {"ok": True, "launched": b["name"], "profile": profile_id}


def _window_handles() -> set:
    try:
        from agent.services import app_inventory as inv
        return {w["hwnd"] for w in inv.app_windows()}
    except Exception:
        return set()


def _maximize_new_window(before: set, word: str, wait_s: float = 8.0) -> None:
    """The browser window this launch opened: full size (never the half-width window a profile remembered) and on top of the
    screen. A window that was already open is left exactly as it was; only the one this call created is touched."""
    try:
        import time
        from agent.services import app_inventory as inv
        end = time.time() + wait_s
        while time.time() < end:
            time.sleep(0.5)
            fresh = [w for w in inv.app_windows() if w["hwnd"] not in before and word.lower() in (w.get("title") or "").lower()]
            if fresh:
                time.sleep(0.5)
                hwnd = fresh[-1]["hwnd"]
                if not inv._user32.IsZoomed(hwnd):
                    inv._user32.ShowWindow(hwnd, inv.SW["maximize"])
                inv.bring_to_front(hwnd)
                return
    except Exception:
        pass
