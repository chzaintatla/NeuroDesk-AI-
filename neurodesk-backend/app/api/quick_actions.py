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
    command = await create_and_dispatch(db, user, req.device_id, label, plan)
    return {"command_id": command.id, "status": command.status, "label": label}
