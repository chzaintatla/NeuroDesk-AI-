"""Ready-made desktop actions (System, Browser, Email, Files) shared by the desktop and mobile apps.

The catalog lives here so both apps show exactly the same tools, and every action is built from a
fixed template: the user only ever supplies *values* (a search phrase, an email address, a folder
choice), which are validated and URL-encoded, never PowerShell. Each action goes through the same
Permission Engine, queue and audit trail as a typed command (see dispatch_service.create_and_dispatch).
"""
import re
from typing import Callable, Dict, List, Optional
from urllib.parse import quote

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.models import Device, User
from app.services.dispatch_service import create_and_dispatch
from app.services import conversation_service

router = APIRouter(prefix="/actions", tags=["Quick Actions"])

_FOLDERS = {"desktop": "Desktop", "documents": "Documents", "downloads": "Downloads", "pictures": "Pictures", "music": "Music", "videos": "Videos"}
_URL_OK = re.compile(r"https?://[A-Za-z0-9\-._~:/?#\[\]@!&'()*+,;=%]+")
_EMAIL_OK = re.compile(r"[A-Za-z0-9_.+\-]+@[A-Za-z0-9\-]+\.[A-Za-z0-9\-.]+")


def _enc(value: str, limit: int = 500) -> str:
    """URL-encode a user value. The result only has letters, digits and %XX, so it can never
    break out of a double-quoted PowerShell string."""
    return quote((value or "").strip()[:limit], safe="")


def _plan(tool: str, action: str, target: str, script: str, agent_type: str = "powershell", confirm: bool = False) -> dict:
    return {
        "tool": tool, "action": action, "target": target, "agent_type": agent_type,
        "powershell_command": script, "requires_confirmation": confirm, "steps": [action],
    }


def _start(url: str) -> str:
    return f'Start-Process "{url}"'


def _folder(params: dict) -> str:
    key = (params.get("folder") or "downloads").lower()
    if key not in _FOLDERS:
        raise HTTPException(status_code=400, detail="Unknown folder")
    return _FOLDERS[key]


# --- action builders: each returns (label for history, plan) ------------------------------------

def _open_url(p):
    url = (p.get("url") or "").strip()
    if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", url):
        url = "https://" + url
    if not _URL_OK.fullmatch(url):
        raise HTTPException(status_code=400, detail="That doesn't look like a valid web address")
    return f"Open {url[:60]}", _plan("browser", "open_url", url, _start(url), "browser_open")


def _search(p):
    q = _enc(p.get("query"))
    if not q:
        raise HTTPException(status_code=400, detail="Enter something to search for")
    return f"Search the web: {(p.get('query') or '')[:50]}", _plan("browser", "search", p.get("query", ""), _start(f"https://www.google.com/search?q={q}"), "browser_open")


def _youtube(p):
    q = _enc(p.get("query"))
    if not q:
        raise HTTPException(status_code=400, detail="Enter something to search for")
    return f"Search YouTube: {(p.get('query') or '')[:50]}", _plan("browser", "search", p.get("query", ""), _start(f"https://www.youtube.com/results?search_query={q}"), "browser_open")


def _site(url: str, name: str):
    return lambda p: (f"Open {name}", _plan("browser", "open_url", url, _start(url), "browser_open"))


def _gmail_compose(p):
    to = (p.get("to") or "").strip()
    if to and not _EMAIL_OK.fullmatch(to):
        raise HTTPException(status_code=400, detail="Enter a valid email address")
    url = f"https://mail.google.com/mail/?view=cm&fs=1&to={_enc(to)}&su={_enc(p.get('subject'), 200)}&body={_enc(p.get('body'), 2000)}"
    return f"Compose an email to {to or 'someone'}", _plan("email", "compose", to, _start(url), "browser_open")


def _open_folder(p):
    name = _folder(p)
    return f"Open the {name} folder", _plan("file", "open_folder", name, f'Start-Process explorer.exe "$env:USERPROFILE\\{name}"')


def _list_folder(p):
    name = _folder(p)
    script = (f'Get-ChildItem "$env:USERPROFILE\\{name}" | Sort-Object LastWriteTime -Descending | Select-Object -First 15 | '
              'ForEach-Object { $_.Name + "  (" + $_.LastWriteTime.ToString("yyyy-MM-dd HH:mm") + ")" }')
    return f"List recent files in {name}", _plan("file", "list", name, script)


def _find_file(p):
    q = (p.get("query") or "").strip()
    if not q or len(q) > 120 or re.search(r'[\\/:*?"<>|`$]', q):
        raise HTTPException(status_code=400, detail="Enter a file name to look for")
    plan = _plan("file", "fetch", q, "", "file_fetch")
    plan["drives"] = ["C:", "D:", "E:", "F:"]
    return f"Find and send me the file {q}", plan


def _simple(label: str, tool: str, action: str, script: str, confirm: bool = False, agent_type: str = "powershell", target: str = ""):
    return lambda p: (label, _plan(tool, action, target or action, script, agent_type, confirm))


def _media(label: str, key: str):
    return lambda p: (label, _plan("media", key, key, "", "media_action"))


_APP_NAME_OK = re.compile(r"[A-Za-z0-9 ._()+&'\-]{1,80}")


def _app_open(p):
    name = (p.get("name") or "").strip()
    if not _APP_NAME_OK.fullmatch(name):
        raise HTTPException(status_code=400, detail="That app name has characters that are not allowed")
    n = name.replace("'", "''")
    script = (
        f"$n='{n}'; "
        "$app = Get-StartApps | Where-Object { $_.Name -eq $n } | Select-Object -First 1; "
        'if (-not $app) { $app = Get-StartApps | Where-Object { $_.Name -like "*$n*" } | Select-Object -First 1 }; '
        'if ($app) { Start-Process ("shell:AppsFolder\\" + $app.AppID); "Opened " + $app.Name } '
        'else { try { Start-Process $n -ErrorAction Stop; "Opened " + $n } catch { throw "Could not find an app named $n" } }'
    )
    return f"Open {name}", _plan("application", "open", name, script, "open_app")


def _app_close(p):
    pid = (p.get("pid") or "").strip()
    if not re.fullmatch(r"\d{1,9}", pid):
        raise HTTPException(status_code=400, detail="That is not a valid process id")
    # Ask the app to close its window politely (WM_CLOSE; CloseMainWindow() does nothing for Store apps).
    # Modern (Store) apps such as Calculator all live inside one
    # shared "ApplicationFrameHost" process, so that one is never force-killed (it would close every
    # Store app at once); everything else is force-closed only if it ignores the request for 3 seconds.
    script = (
        f"$p = Get-Process -Id {pid} -ErrorAction Stop; $name = $p.ProcessName; "
        "if (-not ('NeuroDesk.Win' -as [type])) { Add-Type -Namespace NeuroDesk -Name Win -MemberDefinition "
        "'[DllImport(\"user32.dll\")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);' }; "
        "if ($p.MainWindowHandle -ne 0) { $null = [NeuroDesk.Win]::PostMessage($p.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }; "
        "Start-Sleep -Seconds 3; $p.Refresh(); "
        "if (-not $p.HasExited -and $name -ne 'ApplicationFrameHost') { $p.Kill() }; "
        '"Closed " + $name'
    )
    return f"Close app (process {pid})", _plan("application", "close", pid, script, "close_app")


_RUNNING = ('Get-Process | Where-Object { $_.MainWindowTitle } | Sort-Object ProcessName | '
            'ForEach-Object { $_.ProcessName + "|" + $_.MainWindowTitle + "|" + $_.Id }')

# ---- Guided flows: search -> the phone shows the matches -> the user picks one (hidden from the Tools catalog) ----

_SEARCH_FOLDERS = {"downloads", "documents", "desktop", "pictures", "music", "videos", "main", "all"}
_QUERY_BAD = re.compile(r'[\\/:*?"<>|`$\r\n]')
_FILE_PATH_OK = re.compile(r'[A-Za-z]:\\[^<>:"|?*\r\n\t]{1,400}')
_PROFILE_OK = re.compile(r"[A-Za-z0-9 ._()@\-]{1,80}")
_BROWSERS = {
    "chrome": ("Chrome", "chrome", [r"$env:ProgramFiles\Google\Chrome\Application\chrome.exe", r"${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", r"$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"]),
    "edge": ("Edge", "msedge", [r"${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", r"$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"]),
    "brave": ("Brave", "brave", [r"$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe", r"${env:ProgramFiles(x86)}\BraveSoftware\Brave-Browser\Application\brave.exe", r"$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe"]),
    "firefox": ("Firefox", "firefox", [r"$env:ProgramFiles\Mozilla Firefox\firefox.exe", r"${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe"]),
}


def _ps_str(value: str) -> str:
    """A PowerShell single-quoted literal: the only special character inside is the quote itself."""
    return "'" + value.replace("'", "''") + "'"


_KNOWN_FOLDERS = (
    "$dl = $null; try { $dl = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path } catch {}; "
    "if (-not $dl) { $dl = Join-Path $env:USERPROFILE 'Downloads' }; "
    "$F = @{ downloads = $dl; documents = [Environment]::GetFolderPath('MyDocuments'); desktop = [Environment]::GetFolderPath('Desktop'); "
    "pictures = [Environment]::GetFolderPath('MyPictures'); music = [Environment]::GetFolderPath('MyMusic'); videos = [Environment]::GetFolderPath('MyVideos') }; "
)


def search_terms(query: str):
    """Splits what the user typed into (whole phrase, name words, extension).
    "Zain's CV.pdf" -> ("zains cv.pdf"? no: possessives dropped) ("zain cv.pdf", ["zain", "cv"], "pdf").
    The extension is kept apart so that "pdf" alone can never make an unrelated file a match."""
    q = query.lower().replace("\u2019", "'")
    q = re.sub(r"'s\b", "", q).replace("'", "").strip()
    m = re.search(r"\.([a-z0-9]{1,5})$", q)
    ext = m.group(1) if m else ""
    name_part = q[: m.start()] if m else q
    words = [w for w in re.split(r"[\s_\-.()\[\]]+", name_part) if w]
    return q, words, ext


def _file_search(p):
    query = (p.get("query") or "").strip()
    if len(query) < 2 or len(query) > 100 or _QUERY_BAD.search(query):
        raise HTTPException(status_code=400, detail="Enter a file name to look for")
    full, words, ext = search_terms(query)
    if not words:
        raise HTTPException(status_code=400, detail="Enter part of the file name, not just the file type")
    folder = (p.get("folder") or "main").lower()
    if folder not in _SEARCH_FOLDERS:
        raise HTTPException(status_code=400, detail="Unknown folder")
    if folder == "main":
        roots = "@($F['downloads'], $F['documents'], $F['desktop'], $F['pictures'])"
    elif folder == "all":
        roots = "@($env:USERPROFILE) + @(Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -ne 'C:\\' } | ForEach-Object { $_.Root })"
    else:
        roots = f"@($F['{folder}'])"
    token_list = ", ".join(_ps_str(w) for w in words)
    # A file is a match when at least half of the name words start a word in its name ("cat" finds
    # "cathedral.pdf" but not "Application.json"). Ranking: exact name first, then most words matched
    # (+1 if the file type matches too), then newest. Output per line: path|bytes|modified
    script = (
        _KNOWN_FOLDERS
        + f"$full = {_ps_str(full)}; $tokens = @({token_list}); $ext = {_ps_str(ext)}; "
        "$need = [Math]::Max(1, [Math]::Ceiling($tokens.Count / 2)); "
        f"$roots = {roots}; "
        "$hits = foreach ($r in $roots) { if ($r -and (Test-Path -LiteralPath $r)) { "
        "Get-ChildItem -LiteralPath $r -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { "
        "$n = $_.Name.ToLower(); $w = $n -split '[\\s_\\-.()\\[\\]]+'; $s = 0; "
        "foreach ($t in $tokens) { if ($w | Where-Object { $_.StartsWith($t) }) { $s++ } }; "
        "if ($s -ge $need) { $e = 0; if ($n -eq $full) { $e = 2 } elseif ($n.Contains($full)) { $e = 1 }; "
        "if ($ext -and $n.EndsWith('.' + $ext)) { $s++ }; "
        "[pscustomobject]@{ P = $_.FullName; E = $e; S = $s; L = $_.Length; M = $_.LastWriteTime } } } } }; "
        "$hits | Sort-Object P -Unique | Sort-Object @{ Expression = 'E'; Descending = $true }, @{ Expression = 'S'; Descending = $true }, "
        "@{ Expression = 'M'; Descending = $true } | Select-Object -First 15 "
        "| ForEach-Object { $_.P + '|' + $_.L + '|' + $_.M.ToString('yyyy-MM-dd HH:mm') }"
    )
    return f"Search for {query}", _plan("file", "search", query, script)


def _file_send(p):
    path = (p.get("path") or "").strip()
    if not _FILE_PATH_OK.fullmatch(path):
        raise HTTPException(status_code=400, detail="That is not a valid file path")
    name = path.rsplit("\\", 1)[-1]
    return f"Send the file {name}", _plan("file", "send", path, "", "file_send")


def _browser_key(p):
    key = (p.get("browser") or "").lower()
    if key not in _BROWSERS:
        raise HTTPException(status_code=400, detail="Choose Chrome, Edge, Firefox or Brave")
    return key


def _browser_profiles(p):
    key = _browser_key(p)
    label = _BROWSERS[key][0]
    if key == "firefox":
        script = (
            "$ini = Join-Path $env:APPDATA 'Mozilla\\Firefox\\profiles.ini'; "
            "if (-not (Test-Path -LiteralPath $ini)) { throw 'Firefox profiles were not found. Is Firefox installed?' }; "
            "Get-Content -LiteralPath $ini | ForEach-Object { if ($_ -match '^Name=(.+)$') { $n = $Matches[1] -replace '\\|', ' '; $n + '|' + $n + '|' } }"
        )
    else:
        folder = {"chrome": r"Google\Chrome", "edge": r"Microsoft\Edge", "brave": r"BraveSoftware\Brave-Browser"}[key]
        script = (
            f"$ls = Join-Path $env:LOCALAPPDATA '{folder}\\User Data\\Local State'; "
            f"if (-not (Test-Path -LiteralPath $ls)) {{ throw '{label} profiles were not found. Is {label} installed?' }}; "
            "$j = Get-Content -LiteralPath $ls -Raw -Encoding UTF8 | ConvertFrom-Json; "
            "foreach ($p in $j.profile.info_cache.PSObject.Properties) { "
            "($p.Name + '|' + ($p.Value.name -replace '\\|', ' ') + '|' + ($p.Value.user_name -replace '\\|', ' ')) }"
        )
    return f"List {label} profiles", _plan("browser", "list_profiles", key, script)


def _browser_open_profile(p):
    key = _browser_key(p)
    label, fallback, candidates = _BROWSERS[key]
    profile = (p.get("profile") or "").strip()
    if not _PROFILE_OK.fullmatch(profile):
        raise HTTPException(status_code=400, detail="That profile name has characters that are not allowed")
    url = (p.get("url") or "").strip()
    if url:
        if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", url):
            url = "https://" + url
        if not _URL_OK.fullmatch(url):
            raise HTTPException(status_code=400, detail="That doesn't look like a valid web address")
    exe_list = ", ".join(f'"{c}"' for c in candidates)
    args = f"@('-no-remote', '-P', '\"{profile}\"')" if key == "firefox" else f"@('--profile-directory=\"{profile}\"')"
    script = (
        f"$exe = @({exe_list}) | Where-Object {{ $_ -and (Test-Path -LiteralPath $_) }} | Select-Object -First 1; "
        f"if (-not $exe) {{ $exe = '{fallback}' }}; "
        f"$a = {args}; "
        + (f"$a += {_ps_str(url)}; " if url else "")
        + f"Start-Process $exe -ArgumentList $a; \"Opened {label} ({profile})\""
    )
    return f"Open {label} ({profile})", _plan("browser", "open_profile", profile, script)


_SCREENSHOT = ('Add-Type -AssemblyName System.Windows.Forms,System.Drawing; '
               '$b=[System.Windows.Forms.SystemInformation]::VirtualScreen; '
               '$bmp=New-Object System.Drawing.Bitmap $b.Width,$b.Height; '
               '$g=[System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Left,$b.Top,0,0,$bmp.Size); '
               '$f=Join-Path "$env:USERPROFILE\\Desktop" ("NeuroDesk-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".png"); '
               '$bmp.Save($f); $g.Dispose(); $bmp.Dispose(); "Screenshot saved: $f"')
_SYSINFO = ('$os=Get-CimInstance Win32_OperatingSystem; $cpu=(Get-CimInstance Win32_Processor | Select-Object -First 1).Name; '
            '"PC: $env:COMPUTERNAME`nOS: $($os.Caption) $($os.Version)`nCPU: $cpu`n'
            'RAM: $([math]::Round($os.TotalVisibleMemorySize/1MB,1)) GB total, $([math]::Round($os.FreePhysicalMemory/1MB,1)) GB free"')

# id -> (group, label, icon, params, builder)
_P_URL = [{"name": "url", "label": "Website address", "placeholder": "example.com", "required": True}]
_P_QUERY = [{"name": "query", "label": "Search for", "placeholder": "What do you want to find?", "required": True}]
_P_FOLDER = [{"name": "folder", "label": "Folder", "type": "choice", "options": list(_FOLDERS), "required": True}]
_ACTIONS: Dict[str, tuple] = {
    # System
    "sys_lock": ("system", "Lock PC", "lock", [], _simple("Lock the PC", "system", "lock", "rundll32.exe user32.dll,LockWorkStation")),
    "sys_sleep": ("system", "Sleep", "bedtime", [], _simple("Put the PC to sleep", "system", "sleep", "rundll32.exe powrprof.dll,SetSuspendState 0,1,0")),
    "sys_restart": ("system", "Restart", "restart_alt", [], _simple("Restart the PC", "system", "restart", "shutdown /r /t 5", confirm=True)),
    "sys_shutdown": ("system", "Shut down", "power_settings_new", [], _simple("Shut down the PC", "system", "shutdown", "shutdown /s /t 5", confirm=True)),
    "sys_cancel": ("system", "Cancel shutdown", "cancel", [], _simple("Cancel a pending shutdown", "system", "cancel", "shutdown /a")),
    "sys_info": ("system", "System info", "info", [], _simple("Show system information", "system", "info", _SYSINFO)),
    "sys_screenshot": ("system", "Screenshot", "screenshot", [], _simple("Take a screenshot", "system", "screenshot", _SCREENSHOT)),
    "sys_vol_up": ("system", "Volume up", "volume_up", [], _media("Volume up", "volume_up")),
    "sys_vol_down": ("system", "Volume down", "volume_down", [], _media("Volume down", "volume_down")),
    "sys_mute": ("system", "Mute", "volume_off", [], _media("Mute / unmute", "mute")),
    # Browser
    "web_open": ("browser", "Open a website", "language", _P_URL, _open_url),
    "web_search": ("browser", "Search the web", "search", _P_QUERY, _search),
    "web_youtube": ("browser", "Search YouTube", "smart_display", _P_QUERY, _youtube),
    "web_gmail": ("browser", "Open Gmail", "mail", [], _site("https://mail.google.com", "Gmail")),
    "web_github": ("browser", "Open GitHub", "code", [], _site("https://github.com", "GitHub")),
    "web_maps": ("browser", "Open Google Maps", "map", [], _site("https://maps.google.com", "Google Maps")),
    # Email
    "mail_compose": ("email", "Compose an email", "edit", [
        {"name": "to", "label": "To", "placeholder": "name@example.com"},
        {"name": "subject", "label": "Subject", "placeholder": "Subject"},
        {"name": "body", "label": "Message", "placeholder": "Write your message", "multiline": True},
    ], _gmail_compose),
    "mail_gmail": ("email", "Open Gmail", "mail", [], _site("https://mail.google.com", "Gmail")),
    "mail_outlook": ("email", "Open Outlook", "markunread_mailbox", [], _site("https://outlook.live.com/mail", "Outlook")),
    # Applications (hidden from the Tools catalog: the phone's Apps screen drives these)
    "app_open": ("apps", "Open app", "apps", [{"name": "name", "label": "App name", "required": True}], _app_open),
    "app_close": ("apps", "Close app", "close", [{"name": "pid", "label": "Process id", "required": True}], _app_close),
    "apps_running": ("apps", "Running apps", "list", [], _simple("List running apps", "system", "list_apps", _RUNNING)),
    # Guided flows (hidden from the Tools catalog; the chat drives these)
    "file_search": ("flows", "Search for a file", "search", [{"name": "query", "label": "File name", "required": True}], _file_search),
    "file_send": ("flows", "Send one file", "send", [{"name": "path", "label": "Path", "required": True}], _file_send),
    "browser_profiles": ("flows", "List browser profiles", "people", [{"name": "browser", "label": "Browser", "required": True}], _browser_profiles),
    "browser_open_profile": ("flows", "Open a browser profile", "open_in_browser", [{"name": "browser"}, {"name": "profile"}, {"name": "url"}], _browser_open_profile),
    # Files
    "file_open": ("files", "Open a folder", "folder_open", _P_FOLDER, _open_folder),
    "file_list": ("files", "List recent files", "list", _P_FOLDER, _list_folder),
    "file_find": ("files", "Find a file and send it to me", "find_in_page", [{"name": "query", "label": "File name", "placeholder": "report.pdf", "required": True}], _find_file),
}

_GROUPS = [
    {"id": "system", "label": "System Control", "icon": "settings_power", "description": "Lock, sleep, restart, volume, screenshots and system details."},
    {"id": "browser", "label": "Browser", "icon": "language", "description": "Open websites and search from your PC's browser."},
    {"id": "email", "label": "Email", "icon": "mail", "description": "Compose emails and open your mailbox."},
    {"id": "files", "label": "Files", "icon": "folder", "description": "Open folders, list recent files, or fetch a file to your phone."},
]


@router.get("/catalog")
def catalog(user: User = Depends(get_current_user)):
    groups = []
    for g in _GROUPS:
        actions = [
            {"id": aid, "label": label, "icon": icon, "params": params}
            for aid, (gid, label, icon, params, _b) in _ACTIONS.items() if gid == g["id"]
        ]
        groups.append({**g, "actions": actions})
    return {"groups": groups}


class RunAction(BaseModel):
    device_id: int
    action: str
    params: Optional[dict] = None
    conversation_id: Optional[int] = None  # run it as part of this chat
    prompt: Optional[str] = None  # what the user typed, saved as their message


@router.post("/run")
async def run_action(req: RunAction, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    spec = _ACTIONS.get(req.action)
    if not spec:
        raise HTTPException(status_code=404, detail="Unknown action")
    device = db.query(Device).filter(Device.id == req.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    # values are strings only; anything else is rejected rather than coerced
    params = {k: v for k, v in (req.params or {}).items() if isinstance(v, str)}
    label, plan = spec[4](params)
    if req.conversation_id:
        conv = conversation_service.get_owned(db, user.id, req.conversation_id)
        if not conv:
            raise HTTPException(status_code=404, detail="Conversation not found")
        if req.prompt and req.prompt.strip():
            user_msg = conversation_service.add_message(db, conv, "user", req.prompt.strip()[:2000], meta={"source": "mobile"})
            if conversation_service.set_provisional_title(conv, req.prompt):
                db.commit()
            await conversation_service.push_message(db, user.id, user_msg)
    command = await create_and_dispatch(db, user, req.device_id, label, plan, source="mobile", conversation_id=req.conversation_id)
    return {"command_id": command.id, "status": command.status, "label": label}
