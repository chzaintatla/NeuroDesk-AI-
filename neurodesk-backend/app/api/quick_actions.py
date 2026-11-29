"""Ready-made desktop actions (System, Browser, Email, Files) shared by the desktop and mobile apps.

The catalog lives here so both apps show exactly the same tools, and every action is built from a
fixed template: the user only ever supplies *values* (a search phrase, an email address, a folder
choice), which are validated and URL-encoded, never PowerShell. Each action goes through the same
Permission Engine, queue and audit trail as a typed command (see dispatch_service.create_and_dispatch).
"""

import json
import re
from datetime import datetime, timedelta
from typing import Dict, Optional
from urllib.parse import quote

from fastapi import APIRouter, Depends, HTTPException
from fastapi.concurrency import run_in_threadpool
from pydantic import BaseModel
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.models import Command, Device, TaskExecution, User
from app.services import conversation_service, email_service
from app.services.dispatch_service import create_and_dispatch, finish_in_conversation
from app.services.event_service import emit_event
from app.websocket.manager import manager
from app.websocket.protocol import build_message

router = APIRouter(prefix="/actions", tags=["Quick Actions"])

_FOLDERS = {
    "desktop": "Desktop",
    "documents": "Documents",
    "downloads": "Downloads",
    "pictures": "Pictures",
    "music": "Music",
    "videos": "Videos",
}
_URL_OK = re.compile(r"https?://[A-Za-z0-9\-._~:/?#\[\]@!&'()*+,;=%]+")
_EMAIL_OK = re.compile(r"[A-Za-z0-9_.+\-]+@[A-Za-z0-9\-]+\.[A-Za-z0-9\-.]+")


def _enc(value: str, limit: int = 500) -> str:
    """URL-encode a user value. The result only has letters, digits and %XX, so it can never
    break out of a double-quoted PowerShell string."""
    return quote((value or "").strip()[:limit], safe="")


def _plan(
    tool: str, action: str, target: str, script: str, agent_type: str = "powershell", confirm: bool = False
) -> dict:
    return {
        "tool": tool,
        "action": action,
        "target": target,
        "agent_type": agent_type,
        "powershell_command": script,
        "requires_confirmation": confirm,
        "steps": [action],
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
    return f"Search the web: {(p.get('query') or '')[:50]}", _plan(
        "browser", "search", p.get("query", ""), _start(f"https://www.google.com/search?q={q}"), "browser_open"
    )


def _youtube(p):
    q = _enc(p.get("query"))
    if not q:  # nothing to search for: YouTube itself
        return "Open YouTube", _plan(
            "browser", "open_url", "https://www.youtube.com", _start("https://www.youtube.com"), "browser_open"
        )
    return f"Search YouTube: {(p.get('query') or '')[:50]}", _plan(
        "browser",
        "search",
        p.get("query", ""),
        _start(f"https://www.youtube.com/results?search_query={q}"),
        "browser_open",
    )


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
    return f"Open the {name} folder", _plan(
        "file", "open_folder", name, f'Start-Process explorer.exe "$env:USERPROFILE\\{name}"'
    )


def _list_folder(p):
    name = _folder(p)
    script = (
        f'Get-ChildItem "$env:USERPROFILE\\{name}" | Sort-Object LastWriteTime -Descending | Select-Object -First 15 | '
        'ForEach-Object { $_.Name + "  (" + $_.LastWriteTime.ToString("yyyy-MM-dd HH:mm") + ")" }'
    )
    return f"List recent files in {name}", _plan("file", "list", name, script)


def _find_file(p):
    q = (p.get("query") or "").strip()
    if not q or len(q) > 120 or re.search(r'[\\/:*?"<>|`$]', q):
        raise HTTPException(status_code=400, detail="Enter a file name to look for")
    plan = _plan("file", "fetch", q, "", "file_fetch")
    plan["drives"] = ["C:", "D:", "E:", "F:"]
    return f"Find and send me the file {q}", plan


def _simple(
    label: str,
    tool: str,
    action: str,
    script: str,
    confirm: bool = False,
    agent_type: str = "powershell",
    target: str = "",
):
    return lambda p: (label, _plan(tool, action, target or action, script, agent_type, confirm))


def _media(label: str, key: str):
    return lambda p: (label, _plan("media", key, key, "", "media_action"))


_APP_NAME_OK = re.compile(r"[A-Za-z0-9 ._()+&'\-]{1,80}")


# Brings a window to the front (restoring it if minimised). This runs in a background process, which Windows only lets
# take the front after an input event of its own: To() sends an Alt tap first.
_FOCUS = (
    "if (-not ('NeuroDesk.Front' -as [type])) { Add-Type -Namespace NeuroDesk -Name Front -MemberDefinition "
    '\'[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c); '
    '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); '
    '[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h); '
    '[DllImport("user32.dll")] public static extern void keybd_event(byte k, byte s, uint f, UIntPtr e); '
    "public static bool To(IntPtr h) { if (IsIconic(h)) ShowWindow(h, 9); keybd_event(0x12, 0, 0, UIntPtr.Zero); "
    "keybd_event(0x12, 0, 2, UIntPtr.Zero); return SetForegroundWindow(h); }' }; "
)

# Names people say -> the name Windows knows the app by.
APP_ALIASES = {
    "vs code": "Visual Studio Code",
    "vscode": "Visual Studio Code",
    "code": "Visual Studio Code",
    "chrome": "Google Chrome",
    "edge": "Microsoft Edge",
    "word": "Word",
    "excel": "Excel",
    "powerpoint": "PowerPoint",
    "file explorer": "File Explorer",
    "explorer": "File Explorer",
    "cmd": "Command Prompt",
    "terminal": "Terminal",
    "claude code": "Claude",
    "android studio": "Android Studio",
    "notepad": "Notepad",
    "calculator": "Calculator",
    "settings": "Settings",
    "spotify": "Spotify",
    "teams": "Microsoft Teams",
    "outlook": "Outlook",
}


def _app_open(p):
    """Check first, then act: an app that is already open is brought to the front (no second copy); otherwise it is
    launched and the app's window is waited for, so "opened" is only said once it is really there."""
    name = (p.get("name") or "").strip()
    if not _APP_NAME_OK.fullmatch(name):
        raise HTTPException(status_code=400, detail="That app name has characters that are not allowed")
    name = APP_ALIASES.get(name.lower(), name)
    script = (
        _FOCUS + f"$n = {_ps_str(name)}; "
        "$app = Get-StartApps | Where-Object { $_.Name -eq $n } | Select-Object -First 1; "
        'if (-not $app) { $app = Get-StartApps | Where-Object { $_.Name -like "*$n*" } | Sort-Object { $_.Name.Length } | Select-Object -First 1 }; '
        "$label = if ($app) { $app.Name } else { $n }; "
        "$short = ($label -split ' ')[-1]; "
        "function Find-Win { Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and ($_.MainWindowTitle -like \"*$label*\" -or $_.ProcessName -ieq ($label -replace ' ', '') -or $_.MainWindowTitle -like \"* - $short\") } | Select-Object -First 1 }; "
        "$w = Find-Win; "
        "if ($w) { [NeuroDesk.Front]::To($w.MainWindowHandle) | Out-Null; "
        "$label + ' is already open; brought it to the front.' } else { "
        "if ($app) { Start-Process ('shell:AppsFolder\\' + $app.AppID) } else { try { Start-Process $n -ErrorAction Stop } catch { throw ('Could not find an app called ' + $n + ' on this PC.') } }; "
        "for ($i = 0; $i -lt 30 -and -not $w; $i++) { Start-Sleep -Milliseconds 500; $w = Find-Win }; "
        "if ($w) { 'Opened ' + $label + '.' } else { 'Started ' + $label + ', but its window has not appeared yet.' } }"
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


_RUNNING = (
    "Get-Process | Where-Object { $_.MainWindowTitle } | Sort-Object ProcessName | "
    'ForEach-Object { $_.ProcessName + "|" + $_.MainWindowTitle + "|" + $_.Id }'
)

# ---- Guided flows: search -> the phone shows the matches -> the user picks one (hidden from the Tools catalog) ----

_SEARCH_FOLDERS = {"downloads", "documents", "desktop", "pictures", "music", "videos", "main", "all"}
_QUERY_BAD = re.compile(r'[\\/:*?"<>|`$\r\n]')
_FILE_PATH_OK = re.compile(r'[A-Za-z]:\\[^<>:"|?*\r\n\t]{1,400}')
_PROFILE_OK = re.compile(r"[A-Za-z0-9 ._()@\-]{1,80}")
_BROWSERS = {
    "chrome": (
        "Chrome",
        "chrome",
        [
            r"$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
            r"${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
            r"$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
        ],
    ),
    "edge": (
        "Edge",
        "msedge",
        [
            r"${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
            r"$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        ],
    ),
    "brave": (
        "Brave",
        "brave",
        [
            r"$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe",
            r"${env:ProgramFiles(x86)}\BraveSoftware\Brave-Browser\Application\brave.exe",
            r"$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe",
        ],
    ),
    "firefox": (
        "Firefox",
        "firefox",
        [r"$env:ProgramFiles\Mozilla Firefox\firefox.exe", r"${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe"],
    ),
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
        _KNOWN_FOLDERS + f"$full = {_ps_str(full)}; $tokens = @({token_list}); $ext = {_ps_str(ext)}; "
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
    last = profile == LAST_PROFILE
    if not last and not _PROFILE_OK.fullmatch(profile):
        raise HTTPException(status_code=400, detail="That profile name has characters that are not allowed")
    url = (p.get("url") or "").strip()
    if url:
        if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", url):
            url = "https://" + url
        if not _URL_OK.fullmatch(url):
            raise HTTPException(status_code=400, detail="That doesn't look like a valid web address")
    exe_list = ", ".join(f'"{c}"' for c in candidates)
    if last and key == "firefox":
        # Firefox starts in its default profile when none is named
        args, shown, pick = "@()", "default profile", ""
    elif last:
        folder = {"chrome": r"Google\Chrome", "edge": r"Microsoft\Edge", "brave": r"BraveSoftware\Brave-Browser"}[key]
        pick = (
            f"$ls = Join-Path $env:LOCALAPPDATA '{folder}\\User Data\\Local State'; $prof = 'Default'; "
            "if (Test-Path -LiteralPath $ls) { try { $j = Get-Content -LiteralPath $ls -Raw -Encoding UTF8 | ConvertFrom-Json; "
            "if ($j.profile.last_used) { $prof = $j.profile.last_used } } catch {} }; "
        )
        args, shown = "@('--profile-directory=\"' + $prof + '\"')", "' + $prof + '"
    else:
        pick = ""
        args = (
            f"@('-no-remote', '-P', '\"{profile}\"')" if key == "firefox" else f"@('--profile-directory=\"{profile}\"')"
        )
        shown = profile
    script = (
        pick
        + f"$exe = @({exe_list}) | Where-Object {{ $_ -and (Test-Path -LiteralPath $_) }} | Select-Object -First 1; "
        f"if (-not $exe) {{ $exe = '{fallback}' }}; "
        f"$a = {args}; "
        + (f"$a += {_ps_str(url)}; " if url else "")
        + f"Start-Process $exe -ArgumentList $a; 'Opened {label} ({shown})'"
        + (f" + ' at ' + {_ps_str(url)}" if url else "")
    )
    plan = _plan("browser", "open_profile", "last used" if last else profile, script)
    plan["browser"] = key  # remembered as the PC's state, so "open YouTube on this profile" can follow
    plan["profile"] = None if last else profile
    if url:
        plan["url"] = url
    return f"Open {label} ({'last used profile' if last else profile})", plan


LAST_PROFILE = "__last__"

# Finds the VS Code command-line launcher (it ships with VS Code; it is not always on PATH).
_FIND_CODE = (
    '$code = @("$env:LOCALAPPDATA\\Programs\\Microsoft VS Code\\bin\\code.cmd", "$env:ProgramFiles\\Microsoft VS Code\\bin\\code.cmd", '
    '"${env:ProgramFiles(x86)}\\Microsoft VS Code\\bin\\code.cmd") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1; '
    "if (-not $code) { $c = Get-Command code -ErrorAction SilentlyContinue; if ($c) { $code = $c.Source } }; "
    "if (-not $code) { throw 'VS Code was not found on this PC. Install it from code.visualstudio.com first.' }; "
)

# Common extensions by the names people actually say, so they install without a marketplace lookup.
VSCODE_EXTENSIONS = {
    "live server": ("ritwickdey.liveserver", "Live Server"),
    "python": ("ms-python.python", "Python"),
    "pylance": ("ms-python.vscode-pylance", "Pylance"),
    "prettier": ("esbenp.prettier-vscode", "Prettier"),
    "eslint": ("dbaeumer.vscode-eslint", "ESLint"),
    "github copilot": ("github.copilot", "GitHub Copilot"),
    "copilot": ("github.copilot", "GitHub Copilot"),
    "copilot chat": ("github.copilot-chat", "GitHub Copilot Chat"),
    "gitlens": ("eamodio.gitlens", "GitLens"),
    "docker": ("ms-azuretools.vscode-docker", "Docker"),
    "flutter": ("dart-code.flutter", "Flutter"),
    "dart": ("dart-code.dart-code", "Dart"),
    "c/c++": ("ms-vscode.cpptools", "C/C++"),
    "c++": ("ms-vscode.cpptools", "C/C++"),
    "java": ("redhat.java", "Language Support for Java"),
    "jupyter": ("ms-toolsai.jupyter", "Jupyter"),
    "remote ssh": ("ms-vscode-remote.remote-ssh", "Remote - SSH"),
    "tailwind": ("bradlc.vscode-tailwindcss", "Tailwind CSS IntelliSense"),
    "tailwind css": ("bradlc.vscode-tailwindcss", "Tailwind CSS IntelliSense"),
    "material icon theme": ("pkief.material-icon-theme", "Material Icon Theme"),
    "code runner": ("formulahendry.code-runner", "Code Runner"),
    "auto rename tag": ("formulahendry.auto-rename-tag", "Auto Rename Tag"),
    "path intellisense": ("christian-kohler.path-intellisense", "Path Intellisense"),
    "error lens": ("usernamehw.errorlens", "Error Lens"),
    "thunder client": ("rangav.vscode-thunder-client", "Thunder Client"),
    "rest client": ("humao.rest-client", "REST Client"),
    "go": ("golang.go", "Go"),
    "rust analyzer": ("rust-lang.rust-analyzer", "rust-analyzer"),
    "vim": ("vscodevim.vim", "Vim"),
    "markdown all in one": ("yzhang.markdown-all-in-one", "Markdown All in One"),
    "intellicode": ("visualstudioexptteam.vscodeintellicode", "IntelliCode"),
    "kotlin": ("fwcd.kotlin", "Kotlin"),
    "php": ("bmewburn.vscode-intelephense-client", "PHP Intelephense"),
    "sqlite": ("alexcvzz.vscode-sqlite", "SQLite"),
}
_EXT_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]{0,62}\.[A-Za-z0-9][A-Za-z0-9._-]{0,80}")
_EXT_QUERY = re.compile(r"[A-Za-z0-9 ._+#/-]{2,60}")


def _resolve_extension(query: str):
    """(id or None, display name, the PowerShell that sets $id and $name)."""
    q = " ".join(query.lower().split())
    if q in VSCODE_EXTENSIONS:
        ext_id, name = VSCODE_EXTENSIONS[q]
        return ext_id, name, f"$id = {_ps_str(ext_id)}; $name = {_ps_str(name)}; "
    if _EXT_ID.fullmatch(query.strip()) and " " not in query.strip():
        return query.strip(), query.strip(), f"$id = {_ps_str(query.strip())}; $name = $id; "
    # Anything else: ask the VS Code Marketplace, and only accept a result whose name contains every word asked for
    # (the marketplace otherwise falls back to popular extensions, and installing the wrong one is worse than none).
    return (
        None,
        query,
        (
            "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; "
            "$body = @{ filters = @(@{ criteria = @(@{ filterType = 10; value = " + _ps_str(query) + " }, "
            "@{ filterType = 8; value = 'Microsoft.VisualStudio.Code' }); pageNumber = 1; pageSize = 10; sortBy = 0; sortOrder = 0 }); "
            "assetTypes = @(); flags = 914 } | ConvertTo-Json -Depth 6; "
            "$r = Invoke-RestMethod -Uri 'https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery' -Method Post "
            "-Body $body -ContentType 'application/json' -Headers @{ Accept = 'application/json;api-version=3.0-preview.1' }; "
            + "$words = @("
            + ", ".join(_ps_str(w) for w in re.findall(r"[a-z0-9+#]+", q) if len(w) > 1 or w in ("c", "r"))
            + "); "
            + "$e = $r.results[0].extensions | Where-Object { $t = ($_.displayName + ' ' + $_.extensionName + ' ' + $_.publisher.publisherName).ToLower(); "
            "-not ($words | Where-Object { -not $t.Contains($_) }) } | Select-Object -First 1; "
            "if (-not $e) { throw ('No VS Code extension matches \"' + " + _ps_str(query) + " + '\".') }; "
            "$id = $e.publisher.publisherName + '.' + $e.extensionName; $name = $e.displayName; "
        ),
    )


def _vscode_install(p):
    query = (p.get("extension") or "").strip()
    if not _EXT_QUERY.fullmatch(query):
        raise HTTPException(status_code=400, detail="Say which extension to install, e.g. Live Server")
    ext_id, name, resolve = _resolve_extension(query)
    script = (
        _FIND_CODE + resolve + "$out = (& $code --install-extension $id --force 2>&1 | Out-String).Trim(); "
        "if ($LASTEXITCODE -ne 0 -or $out -match '(?i)failed|not found|error') { throw ('Could not install ' + $name + ' (' + $id + '): ' + $out) }; "
        "'Installed ' + $name + ' (' + $id + ') in VS Code.'"
    )
    plan = _plan("application", "install", ext_id or query, script)
    plan["extension"] = ext_id or query
    plan["ask_first"] = True  # installs code on the PC
    return f"Install the {name} extension in VS Code", plan


def _vscode_uninstall(p):
    query = (p.get("extension") or "").strip()
    if not _EXT_QUERY.fullmatch(query):
        raise HTTPException(status_code=400, detail="Say which extension to remove")
    known = VSCODE_EXTENSIONS.get(" ".join(query.lower().split()))
    needle = known[0] if known else query
    script = (
        _FIND_CODE + f"$q = {_ps_str(needle)}; $list = & $code --list-extensions; "
        "$id = $list | Where-Object { $_ -ieq $q } | Select-Object -First 1; "
        "if (-not $id) { $id = $list | Where-Object { $_ -ilike ('*' + ($q -replace ' ', '*') + '*') } | Select-Object -First 1 }; "
        "if (-not $id) { throw ('No installed VS Code extension matches \"' + $q + '\".') }; "
        "$out = (& $code --uninstall-extension $id 2>&1 | Out-String).Trim(); "
        "if ($LASTEXITCODE -ne 0) { throw ('Could not remove ' + $id + ': ' + $out) }; "
        "'Removed ' + $id + ' from VS Code.'"
    )
    plan = _plan("application", "uninstall", needle, script)
    plan["ask_first"] = True
    return f"Remove the {known[1] if known else query} extension from VS Code", plan


def _vscode_list(p):
    script = (
        _FIND_CODE
        + "$l = & $code --list-extensions --show-versions; if (-not $l) { 'No extensions are installed.' } else { $l }"
    )
    return "List VS Code extensions", _plan("application", "list", "vscode extensions", script)


# Sets $path from $t: an existing full path, else the first folder (then file) with exactly that name under the
# user's folders and the other drives. Build / dependency folders are skipped.
_FIND_PATH = (
    "$path = $null; "
    "if ((Split-Path $t -IsAbsolute) -and (Test-Path -LiteralPath $t)) { $path = $t } else { "
    '$roots = @($root, "$env:USERPROFILE\\Desktop", "$env:USERPROFILE\\Documents", "$env:USERPROFILE\\Downloads", "$env:USERPROFILE\\source", "$env:USERPROFILE\\Projects", $env:USERPROFILE) '
    "+ @(Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -ne 'C:\\' } | ForEach-Object { $_.Root }); "
    "$skip = '\\\\(node_modules|\\.git|AppData|\\.venv|venv|build|dist|\\.dart_tool)(\\\\|$)'; "
    "foreach ($r in $roots) { if (-not $path -and $r -and (Test-Path -LiteralPath $r)) { "
    "$hit = Get-ChildItem -LiteralPath $r -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $t -and $_.FullName -notmatch $skip } | Select-Object -First 1; "
    "if ($hit) { $path = $hit.FullName } } }; "
    "if (-not $path) { foreach ($r in $roots) { if (-not $path -and $r -and (Test-Path -LiteralPath $r)) { "
    "$hit = Get-ChildItem -LiteralPath $r -File -Recurse -Depth 4 -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $t -and $_.FullName -notmatch $skip } | Select-Object -First 1; "
    "if ($hit) { $path = $hit.FullName } } } } }; "
    "if (-not $path) { throw ('Could not find a folder or file called \"' + $t + '\".') }; "
)

_TARGET_OK = re.compile(r"[A-Za-z]:\\[^<>\"|?*\r\n\t]{0,400}|[A-Za-z0-9 ._()\-]{1,80}")


def _vscode_open(p):
    """Opens a folder or file in VS Code: a full path, or a name found under the usual places."""
    target = (p.get("target") or "").strip().strip("\"'")
    if not _TARGET_OK.fullmatch(target):
        raise HTTPException(status_code=400, detail="Say which folder or file to open")
    root = (p.get("root") or "").strip()
    if root and not _DIR_PATH_OK.fullmatch(root):
        root = ""
    script = (
        _FIND_CODE
        + f"$t = {_ps_str(target)}; $root = {_ps_str(root) if root else '$null'}; "
        + _FIND_PATH
        + "if (Test-Path -LiteralPath $path -PathType Leaf) { & $code -r $path } else { & $code $path }; "
        "'Opened ' + $path + ' in VS Code.'"
    )
    plan = _plan("application", "open", "Visual Studio Code", script)
    plan["open_path"] = target
    return f"Open {target} in VS Code", plan


_DIR_PATH_OK = re.compile(r'[A-Za-z]:\\(?:[^<>:"|?*\r\n\t]{0,400})')


def _dir_list(p):
    """The PC's folders, like a file manager. No path: the usual folders and every drive.
    Each line: kind|name|full path|size in bytes|modified (kind = place, drive, folder or file)."""
    path = (p.get("path") or "").strip()
    if path and not _DIR_PATH_OK.fullmatch(path):
        raise HTTPException(status_code=400, detail="That is not a folder on the PC")
    if not path:
        script = (
            _KNOWN_FOLDERS
            + "foreach ($k in @('desktop','documents','downloads','pictures','music','videos')) { $v = $F[$k]; "
            "if ($v -and (Test-Path -LiteralPath $v)) { 'place|' + (Split-Path $v -Leaf) + '|' + $v + '||' } }; "
            "Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Used -ne $null -or $_.Free -ne $null } | ForEach-Object { "
            "$label = $_.Name + ':'; try { $vol = Get-Volume -DriveLetter $_.Name -ErrorAction Stop; if ($vol.FileSystemLabel) { $label = $vol.FileSystemLabel + ' (' + $_.Name + ':)' } } catch {}; "
            "'drive|' + $label + '|' + $_.Root + '|' + [int64]($_.Free) + '|' + [int64]($_.Used + $_.Free) }"
        )
        return "List the PC's folders", _plan("file", "list", "This PC", script)
    script = (
        f"$p = {_ps_str(path)}; if (-not (Test-Path -LiteralPath $p -PathType Container)) {{ throw 'That folder does not exist any more.' }}; "
        "$items = Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::Hidden) -and -not ($_.Attributes -band [IO.FileAttributes]::System) }; "
        "$items | Where-Object { $_.PSIsContainer } | Sort-Object Name | Select-Object -First 300 | ForEach-Object { 'folder|' + $_.Name + '|' + $_.FullName + '||' + $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm') }; "
        "$items | Where-Object { -not $_.PSIsContainer } | Sort-Object Name | Select-Object -First 500 | ForEach-Object { 'file|' + $_.Name + '|' + $_.FullName + '|' + $_.Length + '|' + $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm') }"
    )
    return f"List {path[-60:]}", _plan("file", "list", path, script)


def _folder_search(p):
    """Folders whose name matches, across the whole PC. Each line: full path|items inside|modified."""
    query = (p.get("query") or "").strip()
    if len(query) < 2 or len(query) > 100 or _QUERY_BAD.search(query):
        raise HTTPException(status_code=400, detail="Enter a folder name to look for")
    full, words, _ = search_terms(query)
    if not words:
        raise HTTPException(status_code=400, detail="Enter a folder name to look for")
    token_list = ", ".join(_ps_str(w) for w in words)
    script = (
        f"$full = {_ps_str(full)}; $tokens = @({token_list}); $need = [Math]::Max(1, [Math]::Ceiling($tokens.Count / 2)); "
        "$roots = @($env:USERPROFILE) + @(Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -ne 'C:\\' } | ForEach-Object { $_.Root }); "
        "$skip = '\\\\(node_modules|\\.[^\\\\]+|AppData|venv|build|dist|obj|bin|\\$Recycle\\.Bin)(\\\\|$)'; "
        "$hits = foreach ($r in $roots) { if ($r -and (Test-Path -LiteralPath $r)) { "
        "Get-ChildItem -LiteralPath $r -Directory -Recurse -Depth 5 -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch $skip } | ForEach-Object { "
        "$n = $_.Name.ToLower(); $w = $n -split '[\\s_\\-.()\\[\\]]+'; $s = 0; "
        "foreach ($t in $tokens) { if ($w | Where-Object { $_.StartsWith($t) }) { $s++ } }; "
        "if ($s -ge $need) { $e = 0; if ($n -eq $full) { $e = 2 } elseif ($n.Contains($full)) { $e = 1 }; "
        "[pscustomobject]@{ P = $_.FullName; E = $e; S = $s; M = $_.LastWriteTime } } } } }; "
        "$hits | Sort-Object P -Unique | Sort-Object @{ Expression = 'E'; Descending = $true }, @{ Expression = 'S'; Descending = $true }, @{ Expression = 'M'; Descending = $true } "
        "| Select-Object -First 12 | ForEach-Object { $c = @(Get-ChildItem -LiteralPath $_.P -Force -ErrorAction SilentlyContinue).Count; "
        "$_.P + '|' + $c + '|' + $_.M.ToString('yyyy-MM-dd HH:mm') }"
    )
    return f"Search for the folder {query}", _plan("file", "search", query, script)


MAX_ZIP_SOURCE_MB = 1024
MAX_ZIP_MB = 100  # the most the PC can send to the phone


def _folder_zip(p):
    """Zips a folder into the PC's temp folder. The last line is  ZIP:<zip path>|<bytes>  so the phone can ask
    for that file next."""
    path = (p.get("path") or "").strip()
    if not _DIR_PATH_OK.fullmatch(path) or len(path) <= 3:
        raise HTTPException(status_code=400, detail="That is not a folder that can be zipped")
    script = (
        f"$src = {_ps_str(path)}; if (-not (Test-Path -LiteralPath $src -PathType Container)) {{ throw 'That folder does not exist.' }}; "
        "$files = Get-ChildItem -LiteralPath $src -Recurse -File -Force -ErrorAction SilentlyContinue; "
        "if (-not $files) { throw 'That folder is empty.' }; "
        "$total = ($files | Measure-Object Length -Sum).Sum; "
        f"if ($total -gt {MAX_ZIP_SOURCE_MB}MB) {{ throw ('That folder is ' + [math]::Round($total / 1MB) + ' MB; folders over {MAX_ZIP_SOURCE_MB} MB are too big to send.') }}; "
        "$dir = Join-Path $env:TEMP 'NeuroDesk'; New-Item -ItemType Directory -Path $dir -Force | Out-Null; "
        "$name = (Split-Path $src -Leaf) -replace '[^A-Za-z0-9 ._()-]', '_'; "
        "$zip = Join-Path $dir ($name + '.zip'); if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }; "
        "Add-Type -AssemblyName System.IO.Compression.FileSystem; "
        "[IO.Compression.ZipFile]::CreateFromDirectory($src, $zip, [IO.Compression.CompressionLevel]::Optimal, $true); "
        "$size = (Get-Item -LiteralPath $zip).Length; "
        f"if ($size -gt {MAX_ZIP_MB}MB) {{ throw ('The zip is ' + [math]::Round($size / 1MB) + ' MB; the most that can be sent is {MAX_ZIP_MB} MB.') }}; "
        "'Zipped ' + $files.Count + ' files from ' + $src; 'ZIP:' + $zip + '|' + $size"
    )
    return f"Zip the folder {path.rstrip(chr(92)).rsplit(chr(92), 1)[-1]}", _plan("file", "zip", path, script)


# ------------------------------------------------------------ email: send it, do not just open a compose window
MAIL_VIA = ("neurodesk", "gmail")  # Outlook is no longer offered (kept out of every list and send path)


def _mail_fields(p):
    to = (p.get("to") or "").strip()
    if not _EMAIL_OK.fullmatch(to):
        raise HTTPException(status_code=400, detail="Enter a valid email address")
    subject = (p.get("subject") or "").strip()[:200]
    body = (p.get("body") or "").strip()[:5000]
    if not subject and not body:
        raise HTTPException(status_code=400, detail="Write a subject or a message")
    via = (p.get("via") or "neurodesk").strip().lower()
    if via not in MAIL_VIA:
        raise HTTPException(status_code=400, detail="Choose how to send it")
    return to, subject, body, via


def _mail_send(p):
    """gmail: opens Gmail's compose in the browser and presses Send (Ctrl+Enter) once it has loaded.
    neurodesk: sent by the server (see run_action), not by the PC."""
    to, subject, body, via = _mail_fields(p)
    url = f"https://mail.google.com/mail/?view=cm&fs=1&to={_enc(to)}&su={_enc(subject, 200)}&body={_enc(body, 2000)}"
    script = (
        "Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName Microsoft.VisualBasic; "
        + _start(url)
        + "; "
        "$w = $null; for ($i = 0; $i -lt 40 -and -not $w; $i++) { Start-Sleep -Milliseconds 500; "
        "$w = Get-Process | Where-Object { $_.MainWindowTitle -match 'Gmail|Compose|Inbox' } | Select-Object -First 1 }; "
        "if (-not $w) { throw 'Gmail did not open. Make sure you are signed in to Gmail in your browser.' }; "
        "if ($w.MainWindowTitle -match 'Sign in|Google Accounts') { throw 'Gmail asks you to sign in first.' }; "
        "Start-Sleep -Seconds 4; [Microsoft.VisualBasic.Interaction]::AppActivate($w.Id) | Out-Null; Start-Sleep -Milliseconds 600; "
        "[System.Windows.Forms.SendKeys]::SendWait('^{ENTER}'); Start-Sleep -Seconds 3; "
        "$after = (Get-Process -Id $w.Id -ErrorAction SilentlyContinue).MainWindowTitle; "
        f"'Pressed Send in Gmail for the email to ' + {_ps_str(to)} + '. Check Gmail if you want to be sure it went.'"
    )
    plan = _plan("email", "send", to, script)
    plan["ask_first"] = True  # sending mail on the user's behalf always gets a question
    plan["via"] = via
    return f"Send an email to {to}", plan


_PROMPT_BAD = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f]")


def _claude_open(p):
    """Opens Claude. With a folder: Claude Code (the `claude` command) in that folder, in a new terminal window.
    With a prompt: Claude Code starts on that prompt. Without Claude Code installed, the Claude app opens and the
    prompt is put on the clipboard to paste."""
    target = (p.get("target") or "").strip().strip("\"'")
    prompt = (p.get("prompt") or "").strip()
    if target and not _TARGET_OK.fullmatch(target):
        raise HTTPException(status_code=400, detail="Say which folder to open")
    if len(prompt) > 4000 or _PROMPT_BAD.search(prompt):
        raise HTTPException(status_code=400, detail="That prompt is too long")
    script = "$path = $null; "
    if target:
        script += (
            f"$t = {_ps_str(target)}; "
            + _FIND_PATH
            + "if (Test-Path -LiteralPath $path -PathType Leaf) { $path = Split-Path $path -Parent }; "
        )
    script += (
        "$cli = Get-Command claude -ErrorAction SilentlyContinue; "
        'if (-not $cli) { foreach ($c in @("$env:USERPROFILE\\.local\\bin\\claude.exe", "$env:APPDATA\\npm\\claude.cmd")) { if (Test-Path -LiteralPath $c) { $cli = $c } } }; '
    )
    if prompt:
        # the prompt goes through a file: it is read as one argument, never run as code
        script += (
            "$dir = Join-Path $env:TEMP 'NeuroDesk'; New-Item -ItemType Directory -Path $dir -Force | Out-Null; "
            f"$pf = Join-Path $dir 'claude_prompt.txt'; Set-Content -LiteralPath $pf -Value {_ps_str(prompt)} -Encoding UTF8; "
        )
    run = (
        "claude (Get-Content -Raw -LiteralPath (Join-Path $env:TEMP ''NeuroDesk\\claude_prompt.txt''))"
        if prompt
        else "claude"
    )
    script += (
        "if ($cli) { $wd = if ($path) { $path } else { $env:USERPROFILE }; "
        f"Start-Process powershell -WorkingDirectory $wd -ArgumentList @('-NoExit', '-Command', '{run}'); "
        "'Opened Claude Code in ' + $wd" + (" + ' with your prompt.'" if prompt else "") + " } else { "
        "$app = Get-StartApps | Where-Object { $_.Name -eq 'Claude' } | Select-Object -First 1; "
        "if (-not $app) { throw 'Claude is not installed on this PC (neither the Claude app nor Claude Code).' }; "
        "Start-Process ('shell:AppsFolder\\' + $app.AppID); "
        + (
            f"Set-Clipboard -Value {_ps_str(prompt)}; 'Opened the Claude app. Your prompt is on the clipboard: paste it with Ctrl+V.'"
            if prompt
            else "'Opened the Claude app.' + $(if ($path) { ' To work on ' + $path + ', add the folder inside Claude.' } else { '' })"
        )
        + " }"
    )
    plan = _plan("application", "open", "Claude", script)
    plan["claude"] = True
    if target:
        plan["open_path"] = target
    return ("Ask Claude: " + prompt[:60]) if prompt else (f"Open {target} in Claude" if target else "Open Claude"), plan


def _path_open(p):
    """Opens exactly the path given: a folder in File Explorer, a file in its usual app."""
    path = (p.get("path") or "").strip().strip("\"'")
    if not _DIR_PATH_OK.fullmatch(path):
        raise HTTPException(status_code=400, detail="That is not a full path on the PC")
    script = (
        f"$t = {_ps_str(path)}; if (-not (Test-Path -LiteralPath $t)) {{ throw ('Nothing exists at ' + $t) }}; "
        "if (Test-Path -LiteralPath $t -PathType Container) { Start-Process explorer.exe -ArgumentList ('\"' + $t + '\"'); 'Opened the folder ' + $t } "
        "else { Invoke-Item -LiteralPath $t; 'Opened ' + $t }"
    )
    plan = _plan("file", "open", path, script)
    plan["open_path"] = path
    return f"Open {path}", plan


def _screenshot_send(p):
    """Captures the screen (bringing the app asked for to the front first) and sends the picture to the chat."""
    focus = (p.get("app") or "").strip()
    if focus and not _APP_NAME_OK.fullmatch(focus):
        raise HTTPException(status_code=400, detail="That app name has characters that are not allowed")
    focus = APP_ALIASES.get(focus.lower(), focus)
    script = ""
    if focus:
        script += (
            _FOCUS + f"$label = {_ps_str(focus)}; $short = ($label -split ' ')[-1]; "
            '$w = Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and ($_.MainWindowTitle -like "*$label*" -or $_.MainWindowTitle -like "* - $short") } | Select-Object -First 1; '
            "if (-not $w) { throw ($label + ' is not open, so there is nothing of it to capture.') }; "
            "[NeuroDesk.Front]::To($w.MainWindowHandle) | Out-Null; Start-Sleep -Milliseconds 700; "
        )
    script += (
        "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; "
        "$b = [System.Windows.Forms.SystemInformation]::VirtualScreen; $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height; "
        "$g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size); "
        "$dir = Join-Path $env:TEMP 'NeuroDesk'; New-Item -ItemType Directory -Path $dir -Force | Out-Null; "
        "$f = Join-Path $dir ('Screenshot-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.png'); "
        "$bmp.Save($f, [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose(); "
        "'Screenshot captured' + $(if ($label) { ' of ' + $label } else { '' }) + '.'; 'FILE:' + $f"
    )
    plan = _plan("system", "screenshot", focus or "screen", script)
    plan["then_send_file"] = True  # the server sends the picture to the chat as soon as it is taken
    return ("Screenshot of " + focus) if focus else "Take a screenshot", plan


PROJECT_KINDS = ("run", "build", "install", "test")


def _project_cmd(p):
    """Runs / builds / installs / tests the project in a folder. The command is chosen from what is in the folder
    (Flutter, Node, Django, FastAPI or plain Python, .NET), never taken from the user's text, and runs in a new
    terminal window the user can watch and close."""
    kind = (p.get("kind") or "").lower()
    root = (p.get("root") or "").strip()
    if kind not in PROJECT_KINDS:
        raise HTTPException(status_code=400, detail="Choose run, build, install or test")
    if not _DIR_PATH_OK.fullmatch(root):
        raise HTTPException(status_code=400, detail="Open a project folder first")
    script = (
        f"$ws = {_ps_str(root)}; $k = {_ps_str(kind)}; if (-not (Test-Path -LiteralPath $ws -PathType Container)) {{ throw ('The project folder ' + $ws + ' does not exist.') }}; "
        "$cmd = $null; $what = $null; $venv = Join-Path $ws '.venv\\Scripts\\Activate.ps1'; if (-not (Test-Path $venv)) { $venv = Join-Path $ws 'venv\\Scripts\\Activate.ps1' }; "
        "$py = if (Test-Path $venv) { '. ' + [char]39 + $venv + [char]39 + '; ' } else { '' }; "
        "if (Test-Path (Join-Path $ws 'pubspec.yaml')) { $what = 'Flutter'; $cmd = @{ run = 'flutter run'; build = 'flutter build apk'; install = 'flutter pub get'; test = 'flutter test' }[$k] } "
        "elseif (Test-Path (Join-Path $ws 'package.json')) { $what = 'Node'; $pj = Get-Content -Raw (Join-Path $ws 'package.json') | ConvertFrom-Json; "
        "$run = if ($pj.scripts.dev) { 'npm run dev' } elseif ($pj.scripts.start) { 'npm start' } else { $null }; "
        "$cmd = @{ run = $run; build = $(if ($pj.scripts.build) { 'npm run build' }); install = 'npm install'; test = $(if ($pj.scripts.test) { 'npm test' }) }[$k] } "
        "elseif (Test-Path (Join-Path $ws 'manage.py')) { $what = 'Django'; $cmd = @{ run = $py + 'python manage.py runserver'; install = $py + 'pip install -r requirements.txt'; test = $py + 'python manage.py test' }[$k] } "
        "elseif ((Test-Path (Join-Path $ws 'requirements.txt')) -or (Test-Path (Join-Path $ws 'pyproject.toml')) -or (Test-Path (Join-Path $ws 'main.py'))) { $what = 'Python'; "
        "$app = $null; foreach ($c in @('app\\main.py', 'main.py')) { $f = Join-Path $ws $c; if ((Test-Path $f) -and (Select-String -LiteralPath $f -Pattern 'FastAPI\\(' -Quiet)) { $app = ($c -replace '\\\\', '.' -replace '\\.py$', '') + ':app'; break } }; "
        "$run = if ($app) { $py + 'uvicorn ' + $app + ' --reload' } elseif (Test-Path (Join-Path $ws 'main.py')) { $py + 'python main.py' } else { $null }; "
        "$cmd = @{ run = $run; install = $(if (Test-Path (Join-Path $ws 'requirements.txt')) { $py + 'pip install -r requirements.txt' } else { $py + 'pip install -e .' }); test = $py + 'python -m pytest' }[$k] } "
        "elseif (Get-ChildItem -LiteralPath $ws -Filter *.csproj -ErrorAction SilentlyContinue) { $what = '.NET'; $cmd = @{ run = 'dotnet run'; build = 'dotnet build'; install = 'dotnet restore'; test = 'dotnet test' }[$k] }; "
        "if (-not $cmd) { throw ('I could not tell how to ' + $k + ' the project in ' + $ws + $(if ($what) { ' (' + $what + ')' } else { '' }) + '.') }; "
        "Start-Process powershell -WorkingDirectory $ws -ArgumentList @('-NoExit', '-Command', $cmd); "
        "'Started ' + $cmd + ' in ' + $ws + ' (' + $what + ' project) in a new terminal window.'"
    )
    plan = _plan("powershell", "run", f"{kind} {root}", script)
    plan["ask_first"] = True  # runs the project's own code
    plan["project_kind"] = kind
    plan["workspace"] = root
    name = root.rstrip(chr(92)).rsplit(chr(92), 1)[-1]
    label = {
        "run": f"Run {name}",
        "build": f"Build {name}",
        "install": f"Install the dependencies of {name}",
        "test": f"Run the tests of {name}",
    }[kind]
    return label, plan


_SCREENSHOT = (
    "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; "
    "$b=[System.Windows.Forms.SystemInformation]::VirtualScreen; "
    "$bmp=New-Object System.Drawing.Bitmap $b.Width,$b.Height; "
    "$g=[System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Left,$b.Top,0,0,$bmp.Size); "
    '$f=Join-Path "$env:USERPROFILE\\Desktop" ("NeuroDesk-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".png"); '
    '$bmp.Save($f); $g.Dispose(); $bmp.Dispose(); "Screenshot saved: $f"'
)
_SYSINFO = (
    "$os=Get-CimInstance Win32_OperatingSystem; $cpu=(Get-CimInstance Win32_Processor | Select-Object -First 1).Name; "
    '"PC: $env:COMPUTERNAME`nOS: $($os.Caption) $($os.Version)`nCPU: $cpu`n'
    'RAM: $([math]::Round($os.TotalVisibleMemorySize/1MB,1)) GB total, $([math]::Round($os.FreePhysicalMemory/1MB,1)) GB free"'
)


# --- Windows settings (volume, brightness, dark mode, Settings pages). Values are checked here and only numbers or
# fixed words reach the script, so a spoken or typed value can never add a command.
def _level(p: dict) -> int:
    raw = str((p or {}).get("level", "")).strip().rstrip("%").strip()
    if not raw.isdigit() or not 0 <= int(raw) <= 100:
        raise ValueError("A level from 0 to 100 is needed.")
    return int(raw)


def _volume_script(level: int) -> str:
    # Windows has no plain "set volume" command without extra software: press volume down enough times to reach 0,
    # then up in steps of 2% (50 steps in all). Accurate to about 2%.
    return (
        "Add-Type -Namespace NeuroDesk -Name Keys -MemberDefinition "
        "'[DllImport(\"user32.dll\")] public static extern void keybd_event(byte k, byte s, uint f, System.UIntPtr e);' "
        "-ErrorAction SilentlyContinue; "
        "function Press([byte]$k) { [NeuroDesk.Keys]::keybd_event($k,0,0,[System.UIntPtr]::Zero); "
        "[NeuroDesk.Keys]::keybd_event($k,0,2,[System.UIntPtr]::Zero) }; "
        "for($i=0;$i -lt 50;$i++){ Press 0xAE }; "
        f"for($i=0;$i -lt {round(level / 2)};$i++){{ Press 0xAF }}; "
        f'"Volume set to about {level}%"'
    )


def _brightness_script(level: int) -> str:
    from app.api.settings_scripts import brightness_script

    return brightness_script(level)


def _dark_script(light_value: int, word: str) -> str:
    return (
        r"$p = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'; "
        f"Set-ItemProperty -Path $p -Name AppsUseLightTheme -Value {light_value} -Type DWord; "
        f"Set-ItemProperty -Path $p -Name SystemUsesLightTheme -Value {light_value} -Type DWord; "
        f'"Dark mode {word}"'
    )


def _volume(p):
    n = _level(p)
    return (f"Set volume to {n}%", _plan("system", "set_volume", f"volume {n}", _volume_script(n)))


def _brightness(p):
    n = _level(p)
    return (f"Set brightness to {n}%", _plan("system", "set_brightness", f"brightness {n}", _brightness_script(n)))


def _dark_mode(p):
    state = str((p or {}).get("state", "")).lower()
    if state not in ("on", "off"):
        raise ValueError("Use on or off.")
    return (f"Dark mode {state}", _plan("system", "dark_mode", state, _dark_script(0 if state == "on" else 1, state)))


# Settings pages a user can name -> the ms-settings address (fixed list; the page name is never put in a script raw)
_SETTINGS_PAGES = {
    "settings": "",
    "display": "display",
    "sound": "sound",
    "wifi": "network-wifi",
    "network": "network",
    "bluetooth": "bluetooth",
    "power": "powersleep",
    "notifications": "notifications",
    "storage": "storagesense",
    "windows update": "windowsupdate",
}


def _open_settings(p):
    """Opens the Settings page on the PC AND reports what is on it (networks, devices, resolution, drives...), so the phone
    gets the data it asked for instead of only a window opening on a screen nobody is looking at."""
    from app.api.settings_scripts import SETTINGS_INFO

    page = str((p or {}).get("page", "settings")).lower().strip()
    if page not in _SETTINGS_PAGES:
        raise ValueError("Unknown Settings page.")
    # the heading makes the phone show the report as formatted text (bold title, bullet lists) rather than a grey raw-output box
    script = f"Start-Process 'ms-settings:{_SETTINGS_PAGES[page]}'\n'**{page.title()} settings** (also opened on your PC)'\n''\n"
    info = SETTINGS_INFO.get(page)
    if info:
        script += info
    else:
        script += _SYSINFO
    return (f"Open {page} settings", _plan("system", "open_settings", page, script))


_P_LEVEL = [{"name": "level", "label": "Level (0 to 100)", "placeholder": "50", "required": True}]
_P_STATE = [{"name": "state", "label": "Dark mode", "type": "choice", "options": ["on", "off"], "required": True}]
_P_PAGE = [
    {"name": "page", "label": "Settings page", "type": "choice", "options": list(_SETTINGS_PAGES), "required": True}
]

# id -> (group, label, icon, params, builder)
_P_URL = [{"name": "url", "label": "Website address", "placeholder": "example.com", "required": True}]
_P_QUERY = [{"name": "query", "label": "Search for", "placeholder": "What do you want to find?", "required": True}]
_P_QUERY_OPT = [
    {
        "name": "query",
        "label": "Search for (leave empty to just open YouTube)",
        "placeholder": "What do you want to watch?",
    }
]
_P_FOLDER = [{"name": "folder", "label": "Folder", "type": "choice", "options": list(_FOLDERS), "required": True}]
_ACTIONS: Dict[str, tuple] = {
    # System
    "sys_lock": (
        "system",
        "Lock PC",
        "lock",
        [],
        _simple("Lock the PC", "system", "lock", "rundll32.exe user32.dll,LockWorkStation"),
    ),
    "sys_sleep": (
        "system",
        "Sleep",
        "bedtime",
        [],
        _simple("Put the PC to sleep", "system", "sleep", "rundll32.exe powrprof.dll,SetSuspendState 0,1,0"),
    ),
    "sys_restart": (
        "system",
        "Restart",
        "restart_alt",
        [],
        _simple("Restart the PC", "system", "restart", "shutdown /r /t 5", confirm=True),
    ),
    "sys_shutdown": (
        "system",
        "Shut down",
        "power_settings_new",
        [],
        _simple("Shut down the PC", "system", "shutdown", "shutdown /s /t 5", confirm=True),
    ),
    "sys_cancel": (
        "system",
        "Cancel shutdown",
        "cancel",
        [],
        _simple("Cancel a pending shutdown", "system", "cancel", "shutdown /a"),
    ),
    "sys_info": ("system", "System info", "info", [], _simple("Show system information", "system", "info", _SYSINFO)),
    "sys_screenshot": (
        "system",
        "Screenshot",
        "screenshot",
        [],
        _simple("Take a screenshot", "system", "screenshot", _SCREENSHOT),
    ),
    "sys_vol_up": ("system", "Volume up", "volume_up", [], _media("Volume up", "volume_up")),
    "sys_vol_down": ("system", "Volume down", "volume_down", [], _media("Volume down", "volume_down")),
    "sys_mute": ("system", "Mute", "volume_off", [], _media("Mute / unmute", "mute")),
    "sys_volume": ("system", "Set volume", "volume_up", _P_LEVEL, _volume),
    "sys_brightness": ("system", "Set brightness", "brightness_medium", _P_LEVEL, _brightness),
    "sys_dark_mode": ("system", "Dark mode", "dark_mode", _P_STATE, _dark_mode),
    "sys_settings_page": ("system", "Windows Settings", "settings", _P_PAGE, _open_settings),
    # Browser
    "web_open": ("browser", "Open a website", "language", _P_URL, _open_url),
    "web_search": ("browser", "Search the web", "search", _P_QUERY, _search),
    "web_youtube": ("browser", "Search YouTube", "smart_display", _P_QUERY_OPT, _youtube),
    "web_gmail": ("browser", "Open Gmail", "mail", [], _site("https://mail.google.com", "Gmail")),
    "web_github": ("browser", "Open GitHub", "code", [], _site("https://github.com", "GitHub")),
    "web_maps": ("browser", "Open Google Maps", "map", [], _site("https://maps.google.com", "Google Maps")),
    # Email
    "mail_send": (
        "email",
        "Send an email",
        "send",
        [
            {"name": "to", "label": "To", "placeholder": "name@example.com", "required": True},
            {"name": "subject", "label": "Subject", "placeholder": "Subject"},
            {"name": "body", "label": "Message", "placeholder": "Write your message", "multiline": True},
            {"name": "via", "label": "Send with", "type": "choice", "options": list(MAIL_VIA)},
        ],
        _mail_send,
    ),
    "mail_compose": (
        "email",
        "Compose in Gmail",
        "edit",
        [
            {"name": "to", "label": "To", "placeholder": "name@example.com"},
            {"name": "subject", "label": "Subject", "placeholder": "Subject"},
            {"name": "body", "label": "Message", "placeholder": "Write your message", "multiline": True},
        ],
        _gmail_compose,
    ),
    "mail_gmail": ("email", "Open Gmail", "mail", [], _site("https://mail.google.com", "Gmail")),
    # Applications (hidden from the Tools catalog: the phone's Apps screen drives these)
    "app_open": ("apps", "Open app", "apps", [{"name": "name", "label": "App name", "required": True}], _app_open),
    "app_close": ("apps", "Close app", "close", [{"name": "pid", "label": "Process id", "required": True}], _app_close),
    "apps_running": ("apps", "Running apps", "list", [], _simple("List running apps", "system", "list_apps", _RUNNING)),
    # Guided flows (hidden from the Tools catalog; the chat drives these)
    "file_search": (
        "flows",
        "Search for a file",
        "search",
        [{"name": "query", "label": "File name", "required": True}],
        _file_search,
    ),
    "file_send": ("flows", "Send one file", "send", [{"name": "path", "label": "Path", "required": True}], _file_send),
    "browser_profiles": (
        "flows",
        "List browser profiles",
        "people",
        [{"name": "browser", "label": "Browser", "required": True}],
        _browser_profiles,
    ),
    "path_open": (
        "flows",
        "Open a path",
        "folder_open",
        [{"name": "path", "label": "Full path", "required": True}],
        _path_open,
    ),
    "screenshot_send": (
        "flows",
        "Screenshot to chat",
        "screenshot",
        [{"name": "app", "label": "App"}],
        _screenshot_send,
    ),
    "project_cmd": (
        "flows",
        "Run the project",
        "play_arrow",
        [{"name": "kind", "label": "Run, build, install or test"}, {"name": "root", "label": "Project folder"}],
        _project_cmd,
    ),
    "dir_list": ("flows", "Browse the PC's folders", "folder", [{"name": "path", "label": "Folder"}], _dir_list),
    "folder_search": (
        "flows",
        "Find a folder",
        "search",
        [{"name": "query", "label": "Folder name", "required": True}],
        _folder_search,
    ),
    "folder_zip": (
        "flows",
        "Zip a folder",
        "archive",
        [{"name": "path", "label": "Folder", "required": True}],
        _folder_zip,
    ),
    "claude_open": (
        "flows",
        "Open Claude",
        "smart_toy",
        [{"name": "target", "label": "Folder"}, {"name": "prompt", "label": "Prompt"}],
        _claude_open,
    ),
    "vscode_install": (
        "flows",
        "Install a VS Code extension",
        "extension",
        [{"name": "extension", "label": "Extension", "required": True}],
        _vscode_install,
    ),
    "vscode_uninstall": (
        "flows",
        "Remove a VS Code extension",
        "extension_off",
        [{"name": "extension", "label": "Extension", "required": True}],
        _vscode_uninstall,
    ),
    "vscode_list": ("flows", "List VS Code extensions", "list", [], _vscode_list),
    "vscode_open": (
        "flows",
        "Open in VS Code",
        "code",
        [{"name": "target", "label": "Folder or file", "required": True}, {"name": "root", "label": "Look here first"}],
        _vscode_open,
    ),
    "browser_open_profile": (
        "flows",
        "Open a browser profile",
        "open_in_browser",
        [{"name": "browser"}, {"name": "profile"}, {"name": "url"}],
        _browser_open_profile,
    ),
    # Files
    "file_open": ("files", "Open a folder", "folder_open", _P_FOLDER, _open_folder),
    "file_list": ("files", "List recent files", "list", _P_FOLDER, _list_folder),
    "file_find": (
        "files",
        "Find a file and send it to me",
        "find_in_page",
        [{"name": "query", "label": "File name", "placeholder": "report.pdf", "required": True}],
        _find_file,
    ),
}

_GROUPS = [
    {
        "id": "system",
        "label": "System Control",
        "icon": "settings_power",
        "description": "Lock, sleep, restart, volume, screenshots and system details.",
    },
    {
        "id": "browser",
        "label": "Browser",
        "icon": "language",
        "description": "Open websites and search from your PC's browser.",
    },
    {"id": "email", "label": "Email", "icon": "mail", "description": "Compose emails and open your mailbox."},
    {
        "id": "files",
        "label": "Files",
        "icon": "folder",
        "description": "Open folders, list recent files, or fetch a file to your phone.",
    },
]


@router.get("/catalog")
def catalog(user: User = Depends(get_current_user)):
    groups = []
    for g in _GROUPS:
        actions = [
            {"id": aid, "label": label, "icon": icon, "params": params}
            for aid, (gid, label, icon, params, _b) in _ACTIONS.items()
            if gid == g["id"]
        ]
        groups.append({**g, "actions": actions})
    return {"groups": groups}


class RunAction(BaseModel):
    device_id: int
    action: str
    params: Optional[dict] = None
    conversation_id: Optional[int] = None  # run it as part of this chat
    prompt: Optional[str] = None  # what the user typed, saved as their message


MAIL_PER_DAY = 30


async def _send_mail_from_server(db: Session, user: User, req: "RunAction", params: dict) -> dict:
    """Sends the email straight away from the server (no PC needed), and records it like any other task."""
    to, subject, body, _ = _mail_fields(params)
    since = datetime.utcnow() - timedelta(days=1)
    sent_today = (
        db.query(Command)
        .filter(
            Command.user_id == user.id,
            Command.created_at >= since,
            Command.command.like("Send an email to %"),
            Command.execution_plan.like('%"server_mail": true%'),
        )
        .count()
    )
    if sent_today >= MAIL_PER_DAY:
        raise HTTPException(
            status_code=429, detail=f"You can send up to {MAIL_PER_DAY} emails a day through NeuroDesk mail."
        )
    conv = None
    if req.conversation_id:
        conv = conversation_service.get_owned(db, user.id, req.conversation_id)
        if not conv:
            raise HTTPException(status_code=404, detail="Conversation not found")
    command = Command(
        user_id=user.id,
        device_id=req.device_id,
        command=f"Send an email to {to}",
        status="running",
        conversation_id=conv.id if conv else None,
        execution_plan=json.dumps({"tool": "email", "action": "send", "target": to, "server_mail": True}),
    )
    db.add(command)
    db.commit()
    db.refresh(command)
    db.add(TaskExecution(command_id=command.id, status="running"))
    db.commit()
    if conv:
        msg = conversation_service.add_task_message(db, conv, command, "mobile")
        await conversation_service.push_message(db, user.id, msg, command.status)
    await emit_event(db, command, "task_created", "Task created")
    await emit_event(db, command, "running", "Sending through NeuroDesk mail")
    ok = await run_in_threadpool(email_service.send_user_email, to, subject, body, user.name or user.email, user.email)
    command.status = "completed" if ok else "failed"
    output = (
        f'Sent the email to {to}. It comes from NeuroDesk\'s address as "{user.name or "you"} via NeuroDesk"; replies go to {user.email}.'
        if ok
        else "The email could not be sent. Try again, or choose Gmail on your PC."
    )
    execution = db.query(TaskExecution).filter(TaskExecution.command_id == command.id).first()
    execution.status = command.status
    execution.result = output
    execution.ended_at = datetime.utcnow()
    db.commit()
    await emit_event(db, command, command.status, "Sent" if ok else "Could not send")
    await finish_in_conversation(db, command, command.status, output)
    await manager.send_to_device(
        build_message(
            "task.result",
            {"command_id": command.id, "status": command.status, "output": output},
            task_id=str(command.id),
        ),
        req.device_id,
    )
    return {"command_id": command.id, "status": command.status, "label": f"Send an email to {to}"}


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
    if params.get("url") == "__webmail__":  # "open email on chrome": the user's own web mail
        from app.api.flows import webmail_url

        params["url"] = webmail_url(user.email)
    if (
        req.action == "mail_send"
        and (params.get("via") or "neurodesk").lower() == "neurodesk"
        and not req.conversation_id
    ):
        return await _send_mail_from_server(
            db, user, req, params
        )  # (in a chat the draft is shown for approval first: mail_draft.py)
    label, plan = spec[4](params)
    conv = None
    if req.conversation_id:
        conv = conversation_service.get_owned(db, user.id, req.conversation_id)
        if not conv:
            raise HTTPException(status_code=404, detail="Conversation not found")
        if req.prompt and req.prompt.strip():
            user_msg = conversation_service.add_message(
                db, conv, "user", req.prompt.strip()[:2000], meta={"source": "mobile"}
            )
            if conversation_service.set_provisional_title(conv, req.prompt):
                db.commit()
            await conversation_service.push_message(db, user.id, user_msg)
    if conv is not None:
        routed = await _route_through_chat(db, user, req, conv, params, plan)
        if routed is not None:
            return {"command_id": routed.id, "status": routed.status, "label": label}
    command = await create_and_dispatch(
        db, user, req.device_id, label, plan, source="mobile", conversation_id=req.conversation_id
    )
    return {"command_id": command.id, "status": command.status, "label": label}


# Actions that, from the Tools screen, work exactly like the same request typed in the chat: they ask where to open it
# (browser, then profile) before anything opens, and an email is shown for approval before it is sent.
_WEB_TEXT = {
    "web_gmail": "open gmail",
    "mail_gmail": "open gmail",
    "web_github": "open github",
    "web_maps": "open google maps",
}


async def _route_through_chat(db, user, req, conv, params: dict, plan: dict):
    from app.services import mail_draft

    if req.action in ("mail_send", "mail_compose"):
        via = (params.get("via") or "neurodesk").strip().lower() if req.action == "mail_send" else "gmail"
        return await mail_draft.begin(db, user, req.device_id, conv, mail_draft.fields_from(params, via), "mobile")
    text = _WEB_TEXT.get(req.action)
    if req.action == "web_open":
        text = f"open {plan.get('target')}"
    elif req.action == "web_search":
        text = f"search the web for {(params.get('query') or '').strip()}"
    elif req.action == "web_youtube":
        q = (params.get("query") or "").strip()
        text = f"search {q} on youtube" if q else "open youtube"
    if not text:
        return None
    # the same path as the request typed in the chat: it asks which browser, then which profile, then does it
    from app.api.commands import plan_and_dispatch

    return await plan_and_dispatch(db, user, req.device_id, text, "mobile", conv.id, record=False)
