"""Tool Registry: every action NeuroDesk can take on a PC, by name, with its arguments, risk and the vetted
template that carries it out.

The AI never writes what runs on the PC. It picks tools from this list and fills in their arguments
({"tool": "vscode.open_folder", "arguments": {"path": "F:\\Fyp"}}); `build()` validates the arguments and
turns them into a plan from a fixed, tested template (see app/api/quick_actions.py), so a value can never
break out into code. The plan then goes through the same Permission Engine, queue and audit trail as
everything else (app/services/dispatch_service.py).

The one deliberate escape hatch is `terminal.execute` (a PowerShell command the user asked for in so many
words). It is validated, never runs without the user's approval, and is scored critical when destructive.
"""

import base64
import re
from dataclasses import dataclass, field
from typing import Callable, Dict, Optional, Tuple

from fastapi import HTTPException

from app.api import quick_actions as q

RISK_ORDER = ("safe", "sensitive", "dangerous", "critical")


def max_risk(a: str, b: str) -> str:
    ia = RISK_ORDER.index(a) if a in RISK_ORDER else 1
    ib = RISK_ORDER.index(b) if b in RISK_ORDER else 1
    return RISK_ORDER[max(ia, ib)]


class ToolError(Exception):
    """A tool call that cannot be built: unknown tool, missing or invalid argument."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass(frozen=True)
class Tool:
    name: str
    description: str
    params: Dict[str, str]  # name -> description; a leading "*" marks it required
    risk: str
    build: Callable[[dict, dict], Tuple[str, dict]]  # (arguments, context) -> (label, plan)
    needs_browser: bool = False  # a browser (and profile) must be chosen first
    examples: Tuple[str, ...] = field(default_factory=tuple)

    def required(self):
        return [k for k, v in self.params.items() if v.startswith("*")]


# ------------------------------------------------------------------ helpers

_ABS = re.compile(r'[A-Za-z]:\\[^<>:"|?*\r\n\t]{0,400}')
_REL = re.compile(r'[^<>:"|?*\r\n\t\\/][^<>:"|?*\r\n\t]{0,200}')
_DESTRUCTIVE = re.compile(
    r"(Remove-Item|\brm\b|\bdel\b|\berase\b|rd\s+/s|rmdir|format\s|diskpart|shutdown|Restart-Computer|Stop-Computer|reg\s+delete|Clear-|wipe|cipher\s+/w)",
    re.I,
)
# Things NeuroDesk will not do even when asked: turning off the PC's own protection, touching credentials,
# or hiding what it does (see the OS rule in the project brief).
_FORBIDDEN = re.compile(
    r"(Set-MpPreference|DisableRealtimeMonitoring|Add-MpPreference\s+-Exclusion|bcdedit|vssadmin\s+delete|wbadmin\s+delete|"
    r"netsh\s+advfirewall\s+set\s+\S+\s+state\s+off|Set-ExecutionPolicy\s+(Unrestricted|Bypass)\s+-Scope\s+LocalMachine|"
    r"sekurlsa|mimikatz|lsass|SAM\\|reg\s+save\s+hklm\\(sam|security|system)|cmdkey\s+/list|vaultcmd|"
    r"ConsentPromptBehaviorAdmin|EnableLUA|Invoke-Expression\s*\(\s*\(?New-Object\s+Net\.WebClient|iex\s*\(\s*iwr|"
    r"wevtutil\s+cl|Clear-EventLog|-WindowStyle\s+Hidden)",
    re.I,
)
_CTRL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f]")


def _s(args: dict, key: str, limit: int = 400) -> str:
    v = args.get(key)
    if v is None:
        return ""
    if not isinstance(v, (str, int, float)):
        raise ToolError("INVALID_ARGUMENTS", f"'{key}' must be text")
    return str(v).strip()[:limit]


def _need(args: dict, key: str, what: str, limit: int = 400) -> str:
    v = _s(args, key, limit)
    if not v:
        raise ToolError("MISSING_ARGUMENT", f"Say which {what}.")
    return v


def _where(ctx: dict) -> str:
    st = ctx.get("state") or {}
    return str(st.get("workspace") or st.get("claude_workspace") or st.get("last_folder") or "")


def abs_path(raw: str, ctx: dict) -> str:
    """A full Windows path: kept exactly as given, or a relative one placed inside the folder in use."""
    p = (raw or "").strip().strip("\"'").replace("/", "\\")
    if _ABS.fullmatch(p):
        return p
    base = _where(ctx)
    if base and _REL.fullmatch(p) and ".." not in p.split("\\"):
        return base.rstrip("\\") + "\\" + p.lstrip("\\")
    if not base:
        raise ToolError(
            "PATH_REQUIRED", "Give the full path (for example F:\\Projects\\app), or open a project folder first."
        )
    raise ToolError("INVALID_PATH", "That is not a valid path.")


def _b64(text: str) -> str:
    return base64.b64encode(text.encode("utf-8")).decode("ascii")


def _quick(action_id: str, mapper: Callable[[dict, dict], dict]):
    def build(args: dict, ctx: dict):
        return q._ACTIONS[action_id][4](mapper(args, ctx))

    return build


def _plan(tool: str, action: str, target: str, script: str, **extra) -> dict:
    plan = q._plan(tool, action, target, script)
    plan.update(extra)
    if plan.get("agent_type") == "app_op" and not isinstance(plan.get("args"), dict):
        # the desktop app forwards plan["args"] to the PC agent; without it the target of the step (which app, which
        # folder, which position) would be lost on the way
        skip = {"agent_type", "op", "requires_confirmation", "tool", "action", "target", "steps", "powershell_command"}
        plan["args"] = {
            **{k: v for k, v in extra.items() if k not in skip},
            "name": target,
            "path": target,
            "folder": target,
        }
    return plan


# ------------------------------------------------------------------ files: the PC agent's FileManagerService

_FOP_ACTION = {
    "list_drives": "list",
    "list_directory": "list",
    "details": "read",
    "search": "search",
    "search_folders": "search",
    "open": "open",
    "create_folder": "create",
    "copy": "copy",
    "move": "move",
    "rename": "rename",
    "delete": "delete",
    "zip": "create",
    "verify_zip": "read",
    "extract": "create",
    "send": "read",
}
_PLACES = {
    "downloads": "~\\Downloads",
    "documents": "~\\Documents",
    "desktop": "~\\Desktop",
    "pictures": "~\\Pictures",
    "music": "~\\Music",
    "videos": "~\\Videos",
    "main": "~",
    "all": "~",
}


def _fop(op: str, mapper: Callable[[dict, dict], dict], label: Callable[[dict], str]):
    """A file tool carried out by the agent's FileManagerService (which checks every path again on the PC)."""

    def build(args: dict, ctx: dict):
        a = mapper(args, ctx)
        text = label(a)
        kind = {"list_directory": "view", "send": "send", "list_drives": "drives"}.get(
            op, "results" if op.startswith("search") else "change"
        )
        plan = {
            "agent_type": "file_op",
            "tool": "file",
            "action": _FOP_ACTION[op],
            "op": op,
            "args": a,
            "target": text,
            "purpose": {"kind": kind, "op": op},
        }
        if op == "delete":
            plan["requires_confirmation"] = True
        return text, plan

    return build


def _leaf(p: str) -> str:
    return p.rstrip("\\").rsplit("\\", 1)[-1] or p


def _not_root_or_system(path: str) -> str:
    if re.fullmatch(r"[A-Za-z]:\\?", path) or re.fullmatch(
        r"[A-Za-z]:\\(Windows|Program Files( \(x86\))?|Users)\\?", path, re.I
    ):
        raise ToolError("BLOCKED", "NeuroDesk will not change a drive or a system folder.")
    return path


def _need_abs(a: dict, c: dict) -> str:
    return abs_path(_need(a, "path", "folder"), c)


def _parent(path: str) -> str:
    parent = path.rstrip("\\").rsplit("\\", 1)[0]
    return parent + "\\" if len(parent) == 2 else parent


def _search_root(a: dict, c: dict) -> str:
    root = _s(a, "root")
    if root:
        return abs_path(root, c)
    return _PLACES.get((_s(a, "folder") or "main").lower(), "~")


# ------------------------------------------------------------------ builders that are not quick actions


def _folder_create(args, ctx):
    path = abs_path(_need(args, "path", "folder to create"), ctx)
    script = (
        f"$p = {q._ps_str(path)}; if (Test-Path -LiteralPath $p) {{ throw ('Something already exists at ' + $p) }}; "
        "[IO.Directory]::CreateDirectory($p) | Out-Null; "
        "if (-not (Test-Path -LiteralPath $p -PathType Container)) { throw ('Could not create ' + $p) }; 'Created the folder ' + $p"
    )
    return f"Create the folder {path}", _plan("file", "create", path, script, open_path=path)


def _file_write(overwrite: bool):
    def build(args, ctx):
        path = abs_path(_need(args, "path", "file"), ctx)
        content = args.get("content") or ""
        if not isinstance(content, str) or len(content) > 200_000:
            raise ToolError("INVALID_ARGUMENTS", "The file content is too long.")
        guard = "" if overwrite else "if (Test-Path -LiteralPath $p) { throw ('A file already exists at ' + $p) }; "
        script = (
            f"$p = {q._ps_str(path)}; "
            + guard
            + "$d = Split-Path -Parent $p; if ($d -and -not (Test-Path -LiteralPath $d)) { [IO.Directory]::CreateDirectory($d) | Out-Null }; "
            f"[IO.File]::WriteAllText($p, [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{_b64(content)}'))); "
            "$n = (Get-Item -LiteralPath $p).Length; ($(if ("
            + ("$true" if overwrite else "$false")
            + ") { 'Wrote ' } else { 'Created ' }) + $p + ' (' + $n + ' bytes)')"
        )
        verb = "Write" if overwrite else "Create"
        return f"{verb} the file {path}", _plan(
            "file", "write" if overwrite else "create", path, script, open_path=path
        )

    return build


def _file_read(args, ctx):
    path = abs_path(_need(args, "path", "file to read"), ctx)
    script = (
        f"$p = {q._ps_str(path)}; if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {{ throw ('There is no file at ' + $p) }}; "
        "if ((Get-Item -LiteralPath $p).Length -gt 2MB) { throw 'That file is too big to read here; ask me to send it instead.' }; "
        "Get-Content -LiteralPath $p -TotalCount 300"
    )
    return f"Read {path}", _plan("file", "read", path, script)


def _file_transfer(kind: str):
    def build(args, ctx):
        src = abs_path(_need(args, "source", "file or folder"), ctx)
        if kind == "rename":
            new = _need(args, "new_name", "new name", 200)
            if re.search(r'[\\/:*?"<>|]', new):
                raise ToolError("INVALID_ARGUMENTS", 'A new name cannot contain \\ / : * ? " < > |')
            dst = src.rstrip("\\").rsplit("\\", 1)[0] + "\\" + new
        else:
            dst = abs_path(_need(args, "destination", "destination"), ctx)
        op = {
            "copy": "Copy-Item -LiteralPath $s -Destination $d -Recurse",
            "move": "Move-Item -LiteralPath $s -Destination $d",
            "rename": "Move-Item -LiteralPath $s -Destination $d",
        }[kind]
        script = (
            f"$s = {q._ps_str(src)}; $d = {q._ps_str(dst)}; if (-not (Test-Path -LiteralPath $s)) {{ throw ('Nothing exists at ' + $s) }}; "
            "if ((Test-Path -LiteralPath $d -PathType Leaf) -or ((Test-Path -LiteralPath $d) -and -not (Test-Path -LiteralPath $s -PathType Container) -and -not (Test-Path -LiteralPath $d -PathType Container))) "
            "{ throw ('Something already exists at ' + $d) }; "
            + op
            + " -ErrorAction Stop; "
            + ("if (Test-Path -LiteralPath $s) { throw 'The original is still there.' }; " if kind != "copy" else "")
            + f"'{kind.capitalize()}d ' + $s + ' to ' + $d"
        )
        return f"{kind.capitalize()} {src} to {dst}", _plan("file", kind, src, script)

    return build


def _file_delete(args, ctx):
    path = abs_path(_need(args, "path", "file or folder to delete"), ctx)
    if re.fullmatch(r"[A-Za-z]:\\?", path) or re.fullmatch(
        r"[A-Za-z]:\\(Windows|Program Files( \(x86\))?|Users)\\?", path, re.I
    ):
        raise ToolError("BLOCKED", "NeuroDesk will not delete a drive or a system folder.")
    script = (
        f"$p = {q._ps_str(path)}; if (-not (Test-Path -LiteralPath $p)) {{ throw ('Nothing exists at ' + $p) }}; "
        "Add-Type -AssemblyName Microsoft.VisualBasic; "
        "if (Test-Path -LiteralPath $p -PathType Container) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($p, 'OnlyErrorDialogs', 'SendToRecycleBin') } "
        "else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p, 'OnlyErrorDialogs', 'SendToRecycleBin') }; "
        "if (Test-Path -LiteralPath $p) { throw 'It is still there.' }; 'Moved ' + $p + ' to the Recycle Bin.'"
    )
    return f"Delete {path} (to the Recycle Bin)", _plan("file", "delete", path, script, requires_confirmation=True)


def _app_name(args) -> str:
    name = _need(args, "name", "app", 80)
    if not q._APP_NAME_OK.fullmatch(name):
        raise ToolError("INVALID_ARGUMENTS", "That app name has characters that are not allowed.")
    return q.APP_ALIASES.get(name.lower(), name)


_FIND_WIN = (
    "$short = ($label -split ' ')[-1]; "
    "$ws = @(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and ($_.MainWindowTitle -like \"*$label*\" -or $_.ProcessName -ieq ($label -replace ' ', '') -or $_.MainWindowTitle -like \"* - $short\") }); "
)


def _app_close(args, ctx):
    label = _app_name(args)
    script = (
        f"$label = {q._ps_str(label)}; " + _FIND_WIN + "if (-not $ws) { ($label + ' is not open.'); return }; "
        "foreach ($w in $ws) { $null = $w.CloseMainWindow() }; Start-Sleep -Seconds 3; "
        + _FIND_WIN
        + "if ($ws) { throw ($label + ' did not close. It may be asking to save your work; check the PC.') }; 'Closed ' + $label + '.'"
    )
    return f"Close {label}", _plan("application", "close", label, script, agent_type="close_app")


def _window(code: int, verb: str):
    def build(args, ctx):
        label = _app_name(args)
        script = (
            q._FOCUS
            + f"$label = {q._ps_str(label)}; "
            + _FIND_WIN
            + "if (-not $ws) { throw ($label + ' is not open.') }; "
            f"[NeuroDesk.Front]::ShowWindow($ws[0].MainWindowHandle, {code}) | Out-Null; "
            + ("[NeuroDesk.Front]::SetForegroundWindow($ws[0].MainWindowHandle) | Out-Null; " if code != 6 else "")
            + f"'{verb} ' + $label + '.'"
        )
        return f"{verb} {label}", _plan("application", "focus" if code != 6 else "minimize", label, script)

    return build


def _clipboard_read(args, ctx):
    script = "$c = Get-Clipboard -Raw; if (-not $c) { 'The clipboard is empty.' } else { $c.Substring(0, [Math]::Min(4000, $c.Length)) }"
    return "Read the clipboard", _plan("system", "clipboard_read", "clipboard", script)


def _clipboard_write(args, ctx):
    text = args.get("text") or ""
    if not isinstance(text, str) or not text or len(text) > 20000:
        raise ToolError("INVALID_ARGUMENTS", "Say what to put on the clipboard.")
    script = f"Set-Clipboard -Value ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{_b64(text)}'))); 'Copied to the clipboard.'"
    return "Copy text to the clipboard", _plan("system", "clipboard_write", "clipboard", script)


def _terminal_open(args, ctx):
    folder = _s(args, "folder") or _where(ctx)
    if folder:
        folder = abs_path(folder, ctx)
    script = (
        f"$wd = {q._ps_str(folder)}; if (-not (Test-Path -LiteralPath $wd -PathType Container)) {{ throw ('There is no folder ' + $wd) }}; "
        if folder
        else "$wd = $env:USERPROFILE; "
    ) + "Start-Process powershell -WorkingDirectory $wd -ArgumentList '-NoExit'; 'Opened PowerShell in ' + $wd"
    return f"Open a terminal in {folder or 'your home folder'}", _plan("powershell", "open", folder or "home", script)


def terminal_risk(command: str) -> str:
    return "critical" if _DESTRUCTIVE.search(command or "") else "dangerous"


def _terminal_execute(args, ctx):
    cmd = _need(args, "command", "command to run", 2000)
    if _CTRL.search(cmd):
        raise ToolError("INVALID_ARGUMENTS", "That command has characters that are not allowed.")
    if _FORBIDDEN.search(cmd):
        raise ToolError(
            "BLOCKED",
            "NeuroDesk will not run that: it would weaken the PC's security, touch saved credentials, or hide what it does.",
        )
    folder = _s(args, "folder") or _where(ctx)
    prefix = ""
    if folder:
        folder = abs_path(folder, ctx)
        prefix = f"Set-Location -LiteralPath {q._ps_str(folder)}; "
    # the command arrives as data and is run as one script block, so its output and errors are captured
    script = (
        prefix
        + f"& ([ScriptBlock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{_b64(cmd)}'))))"
    )
    plan = _plan("powershell", "execute", cmd[:200], script, ask_first=True, user_command=cmd)
    if _DESTRUCTIVE.search(cmd):
        plan["requires_confirmation"] = True
    return f"Run in PowerShell: {cmd[:120]}", plan


def _project(args, ctx):
    kind = (_s(args, "kind") or "run").lower()
    folder = _s(args, "folder") or _where(ctx)
    if not folder:
        raise ToolError("PATH_REQUIRED", "Open the project folder first, or say where the project is.")
    return q._project_cmd({"kind": kind, "root": abs_path(folder, ctx)})


def _url_of(args) -> str:
    url = _s(args, "url", 2000)
    if url and not re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://", url):
        url = "https://" + url
    if url and not q._URL_OK.fullmatch(url):
        raise ToolError("INVALID_ARGUMENTS", "That doesn't look like a valid web address.")
    return url


def _browser_args(args) -> dict:
    browser = (_s(args, "browser") or "").lower()
    if browser not in q._BROWSERS:
        raise ToolError("SELECTION_REQUIRED", "Choose a browser first.")
    profile = _s(args, "profile") or q.LAST_PROFILE
    return {"browser": browser, "profile": profile}


def _browser_open(args, ctx):
    return q._browser_open_profile({**_browser_args(args), **({"url": _url_of(args)} if _url_of(args) else {})})


def _browser_search(args, ctx):
    query = _need(args, "query", "thing to search for", 300)
    site = (_s(args, "site") or "google").lower()
    base = {
        "youtube": "https://www.youtube.com/results?search_query=",
        "google": "https://www.google.com/search?q=",
    }.get(site)
    if not base:
        raise ToolError("INVALID_ARGUMENTS", "Search on google or youtube.")
    label, plan = q._browser_open_profile({**_browser_args(args), "url": base + q._enc(query)})
    plan["action"] = "search"
    plan["search"] = query
    return f"Search {site.capitalize()} for {query[:60]}", plan


def _email_fields(args):
    to = _need(args, "to", "recipient", 200)
    if not q._EMAIL_OK.fullmatch(to):
        raise ToolError("INVALID_ARGUMENTS", f"{to} is not a valid email address.")
    subject = _s(args, "subject", 200)
    body = _s(args, "body", 5000)
    if not subject and not body:
        raise ToolError("MISSING_ARGUMENT", "Say the subject or the message.")
    return to, subject, body


def _compose_url(to, subject, body):
    return f"https://mail.google.com/mail/?view=cm&fs=1&to={q._enc(to)}&su={q._enc(subject, 200)}&body={q._enc(body, 2000)}"


def _email_compose(args, ctx):
    to, subject, body = _email_fields(args)
    label, plan = q._browser_open_profile({**_browser_args(args), "url": _compose_url(to, subject, body)})
    plan.update({"tool": "email", "action": "compose", "target": to})
    return f"Draft an email to {to}" + (f" (subject: {subject[:60]})" if subject else ""), plan


def _email_send(args, ctx):
    """Opens Gmail's compose window in the chosen browser profile, checks it is really Gmail (and signed in),
    presses Send, then closes only that tab. Always asks first: the approval shows recipient, subject and text."""
    to, subject, body = _email_fields(args)
    _, opened = q._browser_open_profile({**_browser_args(args), "url": _compose_url(to, subject, body)})
    script = (
        "Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName Microsoft.VisualBasic; "
        + opened["powershell_command"]
        + " | Out-Null; "
        "$w = $null; for ($i = 0; $i -lt 40 -and -not $w; $i++) { Start-Sleep -Milliseconds 500; "
        "$w = Get-Process | Where-Object { $_.MainWindowTitle -match 'Gmail|Compose|Inbox|Sign in|Google Accounts' } | Select-Object -First 1 }; "
        "if (-not $w) { throw 'Gmail did not open in that browser profile.' }; "
        "if ($w.MainWindowTitle -match 'Sign in|Google Accounts') { throw 'Gmail asks you to sign in first in that browser profile. Nothing was sent.' }; "
        "Start-Sleep -Seconds 4; [Microsoft.VisualBasic.Interaction]::AppActivate($w.Id) | Out-Null; Start-Sleep -Milliseconds 600; "
        "[System.Windows.Forms.SendKeys]::SendWait('^{ENTER}'); Start-Sleep -Seconds 3; "
        "$t = (Get-Process -Id $w.Id -ErrorAction SilentlyContinue).MainWindowTitle; "
        "if ($t -match 'Compose') { throw 'Gmail did not send it (the compose window is still open). Check the PC.' }; "
        "[Microsoft.VisualBasic.Interaction]::AppActivate($w.Id) | Out-Null; [System.Windows.Forms.SendKeys]::SendWait('^w'); "
        f"'Sent the email to ' + {q._ps_str(to)} + ' from Gmail and closed the tab NeuroDesk opened.'"
    )
    plan = _plan(
        "email", "send", to, script, ask_first=True, browser=opened.get("browser"), profile=opened.get("profile")
    )
    preview = (body[:120] + ("…" if len(body) > 120 else "")) if body else ""
    label = (
        f"Send an email to {to}"
        + (f" | Subject: {subject[:80]}" if subject else "")
        + (f" | {preview}" if preview else "")
    )
    return label, plan


def _screenshot(args, ctx):
    app = _s(args, "app", 80)
    if app and not q._APP_NAME_OK.fullmatch(app):
        raise ToolError("INVALID_ARGUMENTS", "That app name has characters that are not allowed.")
    # the model sometimes copies the task title ("result (google chrome)"): the app is what is in the brackets
    m = re.fullmatch(r"(?i)(?:the )?result\s*\((.+)\)", app or "")
    if m:
        app = m.group(1).strip()
    delay = args.get("delay") or 0
    try:
        delay = max(0, min(int(delay), 20))
    except (TypeError, ValueError):
        delay = 0
    # a window that is not found gives the whole screen instead of a failed task
    return screenshot_plan(app, soft=bool(args.get("soft", True)), delay=delay)


def screenshot_plan(app: str = "", soft: bool = False, delay: int = 0):
    """Captures the screen and sends it to the chat. With `app`, that window is brought to the front first;
    `soft` captures the screen anyway when the window is not found (used after a task, where a screenshot
    of something is better than none)."""
    label, plan = q._screenshot_send({"app": app} if app else {})
    script = plan["powershell_command"]
    if soft and app:
        script = script.replace(
            "if (-not $w) { throw ($label + ' is not open, so there is nothing of it to capture.') }; ", "if ($w) { "
        ).replace("Start-Sleep -Milliseconds 700; ", "Start-Sleep -Milliseconds 700 }; ", 1)
    if delay:
        script = f"Start-Sleep -Seconds {int(delay)}; " + script
    plan["powershell_command"] = script
    return label, plan


def _media(args, ctx):
    key = (_s(args, "key") or "").lower()
    keys = {"play_pause", "next", "prev", "stop", "volume_up", "volume_down", "mute"}
    if key not in keys:
        raise ToolError("INVALID_ARGUMENTS", "Use play_pause, next, prev, stop, volume_up, volume_down or mute.")
    return f"Media: {key.replace('_', ' ')}", q._plan("media", key, key, "", "media_action")


def _sys(action_id: str):
    return lambda args, ctx: q._ACTIONS[action_id][4]({})


def _settings(action_id: str):
    """A Windows-settings action with the caller's values (checked by the action's builder)."""

    def run(args, ctx):
        try:
            return q._ACTIONS[action_id][4](dict(args or {}))
        except ValueError as e:
            raise ToolError("INVALID_ARGUMENTS", str(e))

    return run


# ------------------------------------------------------------------ the registry

# ------------------------------------------------------------------ browser session (the NeuroDesk extension in the chat's profile)

_PERMISSION_ACTION = {
    "web_search": "search",
    "list_tabs": "read",
    "list_windows": "read",
    "get_window_state": "read",
    "screenshot": "read",
    "new_tab": "open",
    "navigate": "open",
    "focus_tab": "open",
    "duplicate_tab": "open",
    "pin_tab": "open",
    "unpin_tab": "open",
    "restore_closed_tab": "open",
    "focus_window": "open",
    "back": "back",
    "forward": "back",
    "refresh": "open",
    "close_tab": "close",
    "window": "window",
    "close_window": "close_window",
    "media_ops": "media",
    "media_control": "media",
    "page_action": "open",
}
_RESULT_KIND = {
    "web_search": "results",
    "list_tabs": "tabs",
    "list_windows": "windows",
    "close_tab": "closed_tabs",
    "window": "window",
    "close_window": "window",
    "screenshot": "screenshot",
    "media_ops": "media",
    "media_control": "media",
    "page_action": "page",
}


def _int_arg(args: dict, key: str, what: str) -> int:
    try:
        v = int(args.get(key))
    except (TypeError, ValueError):
        raise ToolError("INVALID_ARGUMENTS", f"{what} must be a number (from the tab or window list).")
    if v <= 0:
        raise ToolError("INVALID_ARGUMENTS", f"{what} must be a number (from the tab or window list).")
    return v


def _web_url(args: dict) -> str:
    url = _s(args, "url", 2000).strip()
    if not re.fullmatch(r"https?://[^\s]+", url, re.I):
        raise ToolError("INVALID_ARGUMENTS", "Only web addresses (http or https) can be opened.")
    return url


def _bop(op: str, make_args, label):
    """A step for the NeuroDesk extension in the browser profile chosen in this chat (never a script or shell command)."""

    def build(args, ctx):
        install_id = (ctx or {}).get("browser_install_id")
        if not install_id:
            raise ToolError(
                "SELECTION_REQUIRED",
                'No browser profile is chosen in this chat yet. Say "browser automation" to choose one.',
            )
        a = make_args(args)
        purpose = {"kind": _RESULT_KIND.get(op, "page"), "op": op}
        if op == "web_search":
            purpose["engine"] = a["engine"]
        if op in ("window", "close_window"):
            purpose["action"] = a.get("action", "close_window")
        return label(a), {
            "agent_type": "browser_op",
            "tool": "browser",
            "action": _PERMISSION_ACTION[op],
            "op": op,
            "install_id": install_id,
            "args": a,
            "target": label(a),
            "purpose": purpose,
        }

    return build


def _bwin(action):
    return _bop(
        "window",
        lambda a: {
            "action": action,
            **({"window_id": _int_arg(a, "window_id", "window_id")} if a.get("window_id") else {}),
        },
        lambda a: {
            "minimize": "Minimize the browser window",
            "maximize": "Maximize the browser window",
            "restore": "Restore the browser window",
            "fullscreen": "Make the browser full screen",
            "exit_fullscreen": "Exit full screen",
        }[action],
    )


def _fullscreen(args, ctx):
    on = str(args.get("enabled", "true")).lower() not in ("false", "0", "no", "off")
    return _bwin("fullscreen" if on else "exit_fullscreen")(args, ctx)


def _search_args(a):
    engine = (_s(a, "engine") or "google").lower()
    if engine not in ("google", "youtube", "shopping", "flights", "upwork"):
        raise ToolError("INVALID_ARGUMENTS", "engine must be google, youtube, shopping, flights or upwork.")
    try:
        mx = max(1, min(int(a.get("max") or (20 if engine == "google" else 10)), 30))
    except (TypeError, ValueError):
        raise ToolError("INVALID_ARGUMENTS", "max must be a number.")
    return {"engine": engine, "query": _need(a, "query", "what to search for")[:300], "max": mx}


# ------------------------------------------------------------------ terminals, software, services (the agent's terminal sessions)

_SHELL_KINDS = ("powershell", "pwsh", "cmd")


def _top(op: str, action: str, make_args, label, kind: str):
    def build(args, ctx):
        a = make_args(args, ctx)
        return label(a), {
            "agent_type": "terminal_op",
            "tool": "terminal",
            "action": action,
            "op": op,
            "args": a,
            "target": label(a),
            "purpose": {"kind": kind},
        }

    return build


def _terminal_run(args, ctx):
    from app.security.command_risk import analyze

    cmd = _need(args, "command", "command to run", 4000)
    if _CTRL.search(cmd):
        raise ToolError("INVALID_ARGUMENTS", "That command has characters that are not allowed.")
    shell = (_s(args, "shell") or "powershell").lower()
    if shell not in _SHELL_KINDS:
        raise ToolError("INVALID_ARGUMENTS", "shell must be powershell, pwsh or cmd.")
    risk = analyze(cmd)
    if risk.level == "blocked":
        raise ToolError("BLOCKED", "NeuroDesk will not run that: it " + risk.reasons[0] + ".")
    folder = _s(args, "folder") or _where(ctx)
    a = {"type": shell, "command": cmd, "timeout": 600, **({"cwd": abs_path(folder, ctx)} if folder else {})}
    plan = {
        "agent_type": "terminal_op",
        "tool": "terminal",
        "action": risk.permission_action,
        "op": "run_once",
        "args": a,
        "target": cmd[:200],
        "purpose": {"kind": "run", "n": None, "risk": risk.level},
        "command_risk": risk.level,
    }
    if args.get("ai_generated"):
        plan["ask_first"] = True  # a command the AI wrote is never run without the user seeing and approving it
        plan["ai_generated"] = True
    if risk.confirm_in_chat:
        plan["ask_first"] = True  # high / critical: always asked, whatever the permission mode
    return f"Run in {shell}: {cmd[:80]}", plan


def _pkg_name(args, ctx):
    return {"name": _need(args, "name", "software name", 100)}


def _app_op(tool: str, action: str, label: str, op: str, args: dict, **extra) -> dict:
    """A step the PC agent runs through POST /apps/op (agent/services/desktop_control.py): nothing is run as a script."""
    return _plan(tool, action, label, "", agent_type="app_op", op=op, args=args, **extra)


def _window_op(action: str, verb: str, risk_note: str = ""):
    def build(args, ctx):
        label = _app_name(args)
        a = {"name": label, "action": action}
        if _s(args, "all") in ("true", "1", "yes"):
            a["all"] = True
        return f"{verb} {label}", _app_op("window", action, label, "window_op", a)

    return build


def _window_snap(args, ctx):
    label = _app_name(args)
    pos = (_s(args, "position") or "left").lower()
    if pos not in ("left", "right", "top", "bottom", "maximize", "restore"):
        raise ToolError("INVALID_ARGUMENTS", "position must be left, right, top, bottom, maximize or restore.")
    action = pos if pos in ("maximize", "restore") else f"snap:{pos}"
    return f"Snap {label} to {pos}", _app_op("window", "snap", label, "window_op", {"name": label, "action": action})


def _app_scan(args, ctx):
    label = _app_name(args)
    return f"Scan the controls of {label}", _app_op("application", "scan", label, "app_scan", {"name": label})


def _app_click(args, ctx):
    label = _app_name(args)
    control = _need(args, "control", "button or menu item", 80)
    return f"Click '{control}' in {label}", _app_op(
        "application", "click", label, "app_click", {"name": label, "control": control}
    )


def _app_prompt(args, ctx):
    label = _app_name(args)
    text = _need(args, "text", "prompt to send", 8000)
    send = str(args.get("send", "true")).lower() not in ("false", "0", "no")
    return f"Send a prompt to {label}: {text[:60]}", _app_op(
        "application", "prompt", label, "app_prompt", {"name": label, "text": text, "send": send}
    )


def _app_type(args, ctx):
    label = _app_name(args)
    text = _need(args, "text", "text to type", 500)
    enter = str(args.get("enter", "true")).lower() not in ("false", "0", "no")
    # Calculator: the "=" key gives the answer, Enter works too; the agent reads the display back
    script = f"# typed into {label}"
    return (
        f"Type into {label}: {text[:60]}",
        _plan(
            "application",
            "type",
            label,
            script,
            agent_type="app_op",
            op="app_keys",
            args={"name": label, "text": text, "enter": enter},
        ),
    )


def _app_kill(args, ctx):
    label = _app_name(args)
    return f"End {label} (force quit)", _app_op(
        "application", "kill", label, "app_kill", {"name": label}, requires_confirmation=True
    )


def _ide_name(args) -> str:
    ide = (_s(args, "ide") or "").lower().replace(" ", "").replace("-", "")
    if ide in ("code", "vscode", "visualstudiocode"):
        return "vscode"
    if ide in ("cursor", "antigravity"):
        return ide
    raise ToolError("INVALID_ARGUMENTS", "ide must be vscode, cursor or antigravity.")


def _ide_open(ide: str = ""):
    def build(args, ctx):
        name = ide or _ide_name(args)
        path = abs_path(_need(args, "path", "folder to open"), ctx)
        return f"Open {path} in {name}", _app_op("ide", "open", path, "ide_open", {"ide": name, "path": path})

    return build


def _ide_file(args, ctx):
    name = _ide_name(args)
    path = abs_path(_need(args, "path", "file to open"), ctx)
    a = {"ide": name, "path": path}
    if _s(args, "line").isdigit():
        a["line"] = int(_s(args, "line"))
    return f"Open {_leaf(path)} in {name}", _app_op("ide", "open_file", path, "ide_file", a)


_IDE_COMMANDS = (
    "new_terminal",
    "save_all",
    "close_folder",
    "command_palette",
    "quick_open",
    "toggle_chat",
    "toggle_composer",
)


def _ide_command(command: str = ""):
    def build(args, ctx):
        name = _ide_name(args)
        cmd = command or _s(args, "command")
        if cmd not in _IDE_COMMANDS:
            raise ToolError("INVALID_ARGUMENTS", "command must be one of: " + ", ".join(_IDE_COMMANDS) + ".")
        a = {"ide": name, "command": cmd}
        if _s(args, "folder"):
            a["folder"] = abs_path(_s(args, "folder"), ctx)
        return f"{cmd.replace('_', ' ').capitalize()} in {name}", _app_op("ide", cmd, name, "ide_command", a)

    return build


def _ide_task(args, ctx):
    name = _ide_name(args)
    prompt = _need(args, "task", "task for the IDE's agent", 4000)
    folder = abs_path(_need(args, "folder", "project folder"), ctx)
    return f"Send a task to {name}'s agent in {_leaf(folder)}", _app_op(
        "ide", "send_task", folder, "ide_task", {"ide": name, "folder": folder, "prompt": prompt}
    )


def _ui_tree(args, ctx):
    hwnd = _int_arg(args, "hwnd", "window handle (from window.list)")
    return "Read the controls of a window", _app_op("window", "ui_tree", str(hwnd), "ui_tree", {"hwnd": hwnd})


def _ui_act(args, ctx):
    hwnd = _int_arg(args, "hwnd", "window handle (from window.list)")
    element = _int_arg(args, "element", "element number (from app.ui_tree)")
    act = (_s(args, "action") or "click").lower()
    if act not in ("click", "type", "focus"):
        raise ToolError("INVALID_ARGUMENTS", "action must be click, type or focus.")
    a = {"hwnd": hwnd, "element": element, "action": act}
    if act == "type":
        a["text"] = _need(args, "text", "text to type", 2000)
    return f"{act.capitalize()} control {element} in the window", _app_op("window", f"ui_{act}", str(hwnd), "ui_act", a)


def _search_results_builder(args, ctx):
    q_str = _need(args, "query", "search query")
    count = int(args.get("count") or 10)
    return f'Search for "{q_str}"', _plan(
        "web", "search_results", q_str, "", agent_type="browser_op", op="web_search", query=q_str, max=count
    )


def _page_action_builder(args, ctx):
    act = _need(args, "action", "page action")
    target = _need(args, "target", "action target")
    op_map = {"click_text": "click_text", "hover": "hover", "zoom": "zoom", "find_on_page": "find_on_page"}
    op = op_map.get(act, "click_text")
    return f"Page {act} {target}", _plan(
        "browser", act, target, "", agent_type="browser_op", op=op, text=target, ref=target, level=target, query=target
    )


def _software_chat_only(verb: str):
    def build(args, ctx):
        name = _need(args, "name", f"package to {verb}")
        # a package name is not a winget id: installing needs the search / choose / confirm steps of the chat
        raise ToolError(
            "SELECTION_REQUIRED",
            f'To {verb} {name} NeuroDesk must find the exact package and ask you to confirm. Say "{verb} {name}" in the chat.',
        )

    return build


_software_install = _software_chat_only("install")
_software_uninstall = _software_chat_only("uninstall")
_software_update = _software_chat_only("update")

_T = [
    # full desktop app & window control (Phase 10)
    Tool(
        "window.list",
        "List all open windows with title, process, state and handle.",
        {},
        "safe",
        lambda a, c: ("List open windows", _app_op("window", "list", "", "window_list", {})),
    ),
    Tool(
        "window.focus",
        "Bring an app's window to the front.",
        {"name": "*app name"},
        "safe",
        _window_op("focus", "Bring to the front"),
    ),
    Tool(
        "window.minimize",
        "Minimise an app's window.",
        {"name": "*app name"},
        "safe",
        _window_op("minimize", "Minimise"),
    ),
    Tool(
        "window.maximize",
        "Maximise an app's window.",
        {"name": "*app name"},
        "safe",
        _window_op("maximize", "Maximise"),
    ),
    Tool(
        "window.restore",
        "Restore an app's window to normal size.",
        {"name": "*app name"},
        "safe",
        _window_op("restore", "Restore"),
    ),
    Tool(
        "window.close",
        "Close an app's window politely (it may ask to save; unsaved work is never discarded).",
        {"name": "*app name"},
        "sensitive",
        _window_op("close", "Close"),
    ),
    Tool(
        "window.snap",
        "Snap an app window to left, right, top, bottom, or maximize.",
        {"name": "*app name", "position": "*left|right|top|bottom|maximize"},
        "safe",
        _window_snap,
    ),
    Tool(
        "app.scan",
        "Read an open app's controls (buttons, menus, fields) and save them as a profile for that app.",
        {"name": "*app name"},
        "safe",
        _app_scan,
    ),
    Tool(
        "app.click",
        "Click a button, menu item, tab or list entry by its visible name in an open app (pick a project, New chat, account menu, Log out).",
        {"name": "*app name", "control": "*visible name of the control"},
        "sensitive",
        _app_click,
    ),
    Tool(
        "app.send_prompt",
        "Type a prompt into an AI app's chat box (Claude, Codex, ChatGPT, Antigravity) and send it. Other apps' text boxes: app.type.",
        {"name": "*app name", "text": "*the prompt", "send": "press Enter after pasting (default true)"},
        "sensitive",
        _app_prompt,
    ),
    Tool(
        "app.type",
        "Type text or a calculation into an open app's window (e.g. a sum into Calculator, text into Notepad). Brings the app to the front first; Calculator's answer is read back.",
        {
            "name": "*app name, e.g. Calculator",
            "text": "*text to type, e.g. 10+2*5/8+2+5",
            "enter": "press Enter after typing (default true)",
        },
        "sensitive",
        _app_type,
    ),
    Tool(
        "app.kill",
        "Force-end an application's processes (unsaved work is lost). Always asks first.",
        {"name": "*app name"},
        "dangerous",
        _app_kill,
    ),
    Tool(
        "ide.open",
        "Open a project folder in VS Code, Cursor or Antigravity.",
        {"ide": "*vscode|cursor|antigravity", "path": "*full folder path"},
        "safe",
        _ide_open(),
    ),
    Tool("cursor.open", "Open a folder in Cursor.", {"path": "*full path"}, "safe", _ide_open("cursor")),
    Tool(
        "antigravity.open",
        "Open a folder in Antigravity IDE.",
        {"path": "*full path"},
        "safe",
        _ide_open("antigravity"),
    ),
    Tool(
        "ide.open_file",
        "Open a file (optionally at a line) in an IDE.",
        {"ide": "*vscode|cursor|antigravity", "path": "*full file path", "line": "line number"},
        "safe",
        _ide_file,
    ),
    Tool(
        "ide.recent_projects",
        "List recently opened projects across VS Code, Cursor, and Antigravity.",
        {"ide": "vscode|cursor|antigravity"},
        "safe",
        lambda a, c: (
            "List recent IDE projects",
            _app_op("ide", "recent_projects", "", "recent_projects", {"ide": _ide_name(a)} if _s(a, "ide") else {}),
        ),
    ),
    Tool(
        "ide.new_terminal",
        "Open a new terminal in an IDE.",
        {"ide": "*vscode|cursor|antigravity", "folder": "project folder, to pick its window"},
        "sensitive",
        _ide_command("new_terminal"),
    ),
    Tool(
        "ide.save_all",
        "Save all files in an IDE.",
        {"ide": "*vscode|cursor|antigravity", "folder": "project folder, to pick its window"},
        "sensitive",
        _ide_command("save_all"),
    ),
    Tool(
        "ide.close_folder",
        "Close the open project folder in an IDE.",
        {"ide": "*vscode|cursor|antigravity", "folder": "project folder, to pick its window"},
        "sensitive",
        _ide_command("close_folder"),
    ),
    Tool(
        "ide.send_task",
        "Type a task into an IDE's AI agent (Antigravity chat command, or Cursor / VS Code chat panel) so it carries the task out in the project. For Claude Code use claude.open.",
        {"ide": "*vscode|cursor|antigravity", "folder": "*project folder", "task": "*what the agent should do"},
        "sensitive",
        _ide_task,
    ),
    Tool(
        "app.ui_tree",
        "Read a window's buttons, fields and menus as a numbered list (for apps without a dedicated tool).",
        {"hwnd": "*window handle from window.list"},
        "safe",
        _ui_tree,
    ),
    Tool(
        "app.ui_act",
        "Click, type into or focus one numbered control from app.ui_tree. Never types into password boxes.",
        {
            "hwnd": "*window handle",
            "element": "*control number",
            "action": "click|type|focus",
            "text": "text, for type",
        },
        "sensitive",
        _ui_act,
    ),
    # browser & media control (Phase 11)
    Tool(
        "browser.media_control",
        "Control media playback in the browser (play, pause, mute, seek, volume, speed, fullscreen, next, skip_ad).",
        {"action": "*media action", "value": "optional parameter"},
        "safe",
        _bop(
            "media_ops",
            lambda a: {"action": a.get("action", "play"), "value": a.get("value")},
            lambda a: f"Media {a['action']}",
        ),
        needs_browser=True,
    ),
    Tool(
        "browser.page_action",
        "Interact with the web page by clicking text, hovering, zooming, or finding text.",
        {"action": "*click_text|hover|zoom|find_on_page", "target": "*text or element ref or zoom level"},
        "safe",
        _page_action_builder,
        needs_browser=True,
    ),
    # web search & link results (Phase 12)
    Tool(
        "web.search_results",
        "Search the web and return ranked results with link cards.",
        {"query": "*search query", "count": "number of results (default 10)"},
        "safe",
        _search_results_builder,
    ),
    # software package manager (Phase 13)
    Tool(
        "software.install",
        "Install software using the Windows Package Manager (winget) or curated catalog.",
        {"name": "*package name or winget id"},
        "dangerous",
        _software_install,
    ),
    Tool(
        "software.uninstall",
        "Uninstall software using the Windows Package Manager.",
        {"name": "*package name or winget id"},
        "dangerous",
        _software_uninstall,
    ),
    Tool(
        "software.update",
        "Update installed software to the newest release.",
        {"name": "*package name"},
        "sensitive",
        _software_update,
    ),
    Tool(
        "software.profile",
        "Check the system profile (OS edition, build, architecture, free disk space, RAM, admin status).",
        {},
        "safe",
        lambda a, c: (
            "Check system profile",
            _plan("system", "profile", "", "", agent_type="app_op", op="system_profile"),
        ),
    ),
    # applications and windows
    Tool(
        "app.open",
        "Open an app, or bring it to the front if it is already open (checks its window appears).",
        {"name": "*app name, e.g. Visual Studio Code, Chrome, Notepad, Spotify"},
        "safe",
        _quick("app_open", lambda a, c: {"name": _app_name(a)}),
    ),
    Tool("app.close", "Close an app politely (it may ask to save).", {"name": "*app name"}, "sensitive", _app_close),
    Tool("app.list", "List the apps that have open windows.", {}, "safe", _sys("apps_running")),
    # VS Code
    Tool(
        "vscode.open",
        "Open a folder or file in VS Code. A full path is used exactly; a bare name is searched for.",
        {"path": "*full path, or a folder/file name", "root": "folder to look in first"},
        "safe",
        _quick(
            "vscode_open",
            lambda a, c: {"target": _need(a, "path", "folder or file"), "root": _s(a, "root") or _where(c)},
        ),
    ),
    Tool(
        "vscode.install_extension",
        "Install a VS Code extension.",
        {"extension": "*extension name or id, e.g. Python, Live Server"},
        "sensitive",
        _quick("vscode_install", lambda a, c: {"extension": _need(a, "extension", "extension", 100)}),
    ),
    Tool(
        "vscode.uninstall_extension",
        "Remove a VS Code extension.",
        {"extension": "*extension name or id"},
        "sensitive",
        _quick("vscode_uninstall", lambda a, c: {"extension": _need(a, "extension", "extension", 100)}),
    ),
    Tool("vscode.list_extensions", "List installed VS Code extensions.", {}, "safe", _sys("vscode_list")),
    # Claude Code (development agent)
    Tool(
        "claude.open",
        "Open Claude Code in a folder, optionally with a prompt for it to work on (use this to build features, create UI, fix code).",
        {"folder": "project folder (defaults to the one in use)", "prompt": "what Claude Code should do"},
        "sensitive",
        _quick(
            "claude_open",
            lambda a, c: {
                **({"target": _s(a, "folder") or _where(c)} if (_s(a, "folder") or _where(c)) else {}),
                **({"prompt": _s(a, "prompt", 4000)} if _s(a, "prompt") else {}),
            },
        ),
    ),
    # files and folders
    Tool(
        "file.open",
        "Open a document in its usual app, or a folder in File Explorer (programs and scripts are never started).",
        {"path": "*full path"},
        "safe",
        _fop(
            "open",
            lambda a, c: {"path": abs_path(_need(a, "path", "file or folder"), c)},
            lambda a: f"Open {_leaf(a['path'])}",
        ),
    ),
    Tool(
        "folder.open",
        "Open a folder in File Explorer.",
        {"path": "*full path"},
        "safe",
        _fop(
            "open",
            lambda a, c: {"path": abs_path(_need(a, "path", "folder"), c)},
            lambda a: f"Open {_leaf(a['path'])} in File Explorer",
        ),
    ),
    Tool(
        "folder.list",
        "List what is inside a folder, with sizes and dates (sort: name, type, size, modified). No path: the PC's drives.",
        {"path": "full path", "sort": "name|type|size|modified"},
        "safe",
        lambda a, c: (
            _fop(
                "list_directory",
                lambda a, c: {"path": abs_path(_s(a, "path"), c), "sort": (_s(a, "sort") or "name").lower()},
                lambda a: f"Open {_leaf(a['path'])}",
            )
            if _s(a, "path")
            else _fop("list_drives", lambda a, c: {}, lambda a: "Show the PC's drives")
        )(a, c),
    ),
    Tool(
        "file.list_drives",
        "List the PC's drives (with free space) and main folders.",
        {},
        "safe",
        _fop("list_drives", lambda a, c: {}, lambda a: "Show the PC's drives"),
    ),
    Tool(
        "file.details",
        "Size, dates and checksum of a file, or the size of a folder.",
        {"path": "*full path"},
        "safe",
        _fop(
            "details",
            lambda a, c: {"path": abs_path(_need(a, "path", "file or folder"), c), "folder_size": True},
            lambda a: f"Details of {_leaf(a['path'])}",
        ),
    ),
    Tool(
        "folder.create",
        "Create a new folder (relative names go inside the folder in use).",
        {"path": "*full path or a name"},
        "sensitive",
        _folder_create,
    ),
    Tool(
        "file.create",
        "Create a new file with optional text content (fails if it exists).",
        {"path": "*full path or a name", "content": "file text"},
        "sensitive",
        _file_write(False),
    ),
    Tool(
        "file.write",
        "Replace the content of a file.",
        {"path": "*full path", "content": "*new file text"},
        "dangerous",
        _file_write(True),
    ),
    Tool("file.read", "Read the first lines of a text file.", {"path": "*full path"}, "sensitive", _file_read),
    Tool(
        "file.copy",
        "Copy a file or folder into another folder (never overwrites).",
        {"source": "*full path", "destination": "*full path of the folder to copy into"},
        "sensitive",
        _fop(
            "copy",
            lambda a, c: {
                "source": abs_path(_need(a, "source", "file or folder"), c),
                "destination": abs_path(_need(a, "destination", "destination folder"), c),
            },
            lambda a: f"Copy {_leaf(a['source'])} to {a['destination']}",
        ),
    ),
    Tool(
        "file.move",
        "Move a file or folder into another folder (never overwrites).",
        {"source": "*full path", "destination": "*full path of the folder to move into"},
        "sensitive",
        _fop(
            "move",
            lambda a, c: {
                "source": _not_root_or_system(abs_path(_need(a, "source", "file or folder"), c)),
                "destination": abs_path(_need(a, "destination", "destination folder"), c),
            },
            lambda a: f"Move {_leaf(a['source'])} to {a['destination']}",
        ),
    ),
    Tool(
        "file.rename",
        "Rename a file or folder.",
        {"source": "*full path", "new_name": "*new name"},
        "sensitive",
        _fop(
            "rename",
            lambda a, c: {
                "path": _not_root_or_system(abs_path(_need(a, "source", "file or folder"), c)),
                "name": _need(a, "new_name", "new name", 200),
            },
            lambda a: f"Rename {_leaf(a['path'])} to {a['name']}",
        ),
    ),
    Tool(
        "file.delete",
        "Delete a file or folder (to the Recycle Bin, so it can be restored).",
        {"path": "*full path"},
        "dangerous",
        _fop(
            "delete",
            lambda a, c: {"path": _not_root_or_system(abs_path(_need(a, "path", "file or folder to delete"), c))},
            lambda a: f"Delete {a['path']} (to the Recycle Bin)",
        ),
    ),
    Tool(
        "file.search",
        "Search for files by name words, type and/or modified date under one folder or drive (names only, never contents).",
        {
            "query": "name words (may be empty)",
            "ext": "types, e.g. pdf or 'png jpg'",
            "modified": "today|yesterday|week|YYYY-MM-DD",
            "root": "full path of the folder or drive to search",
            "folder": "downloads|documents|desktop|pictures|music|videos|main",
        },
        "safe",
        _fop(
            "search",
            lambda a, c: {
                "root": _search_root(a, c),
                "name": _s(a, "query", 100),
                "ext": _s(a, "ext", 60),
                "modified": _s(a, "modified", 20),
                "max": 50,
            },
            lambda a: (
                f"Find {a['name'] or 'files'}{' (' + a['ext'] + ')' if a['ext'] else ''} in {'your user folders' if a['root'].startswith('~') else a['root']}"
            ),
        ),
    ),
    Tool(
        "file.send",
        "Send a file from the PC into this chat (a folder is zipped first, then sent).",
        {"path": "*full path of the file or folder"},
        "sensitive",
        _fop(
            "send",
            lambda a, c: {"path": abs_path(_need(a, "path", "file"), c)},
            lambda a: f"Send {_leaf(a['path'])} to the chat",
        ),
    ),
    Tool(
        "folder.find",
        "Search for a folder by name under one folder or drive.",
        {"query": "*folder name", "root": "full path to search in (default: the user's folders)"},
        "safe",
        _fop(
            "search_folders",
            lambda a, c: {"root": _search_root(a, c), "name": _need(a, "query", "folder", 100), "max": 20},
            lambda a: f"Find the folder {a['name']}",
        ),
    ),
    Tool(
        "folder.zip",
        "Make a ZIP of a folder next to it (checked after it is made; the folder is not changed).",
        {"path": "*full path", "name": "zip file name"},
        "sensitive",
        _fop(
            "zip",
            lambda a, c: {
                "path": _need_abs(a, c),
                "destination": _parent(_need_abs(a, c)),
                **({"name": _s(a, "name", 200)} if _s(a, "name") else {}),
            },
            lambda a: f"Zip {_leaf(a['path'])}",
        ),
    ),
    Tool(
        "archive.extract",
        "Extract a .zip into a new folder next to it (unsafe archives are refused).",
        {"path": "*full path of the .zip"},
        "sensitive",
        _fop(
            "extract",
            lambda a, c: {"path": abs_path(_need(a, "path", "zip file"), c)},
            lambda a: f"Extract {_leaf(a['path'])}",
        ),
    ),
    Tool(
        "archive.verify",
        "Check that a .zip is complete and readable.",
        {"path": "*full path of the .zip"},
        "safe",
        _fop(
            "verify_zip",
            lambda a, c: {"path": abs_path(_need(a, "path", "zip file"), c)},
            lambda a: f"Check {_leaf(a['path'])}",
        ),
    ),
    # terminal / projects
    Tool(
        "project.run",
        "Run, build, install dependencies for, or test the project in a folder (the right command is detected: Flutter, Node, Python, Django, .NET).",
        {"kind": "*run|build|install|test", "folder": "project folder (defaults to the one in use)"},
        "sensitive",
        _project,
    ),
    Tool(
        "terminal.open",
        "Open a visible PowerShell window in a folder.",
        {"folder": "folder (defaults to the one in use)"},
        "safe",
        _terminal_open,
    ),
    Tool(
        "terminal.execute",
        "Run a PowerShell command the user explicitly asked for and capture its output. Only when no other tool fits. Always needs approval.",
        {"command": "*the PowerShell command", "folder": "folder to run it in"},
        "dangerous",
        _terminal_execute,
    ),
    Tool(
        "terminal.discover",
        "List the terminals installed on the PC (Windows PowerShell, PowerShell 7, Command Prompt) with their versions.",
        {},
        "safe",
        _top("discover", "list", lambda a, c: {}, lambda a: "Find the terminals on this PC", "discover"),
    ),
    Tool(
        "terminal.list_sessions",
        "List NeuroDesk's open terminal sessions on the PC.",
        {},
        "safe",
        _top("list", "list", lambda a, c: {}, lambda a: "Show the terminal sessions", "list"),
    ),
    Tool(
        "terminal.run",
        "GENERAL TOOL for any task on the PC that no other tool covers (wallpaper, volume, brightness, Bluetooth, Wi-Fi, dark mode, "
        "Recycle Bin, temp files, disk cleanup, processes, network info, downloads, restore points, startup apps, power plan, "
        "any Windows setting): write the Windows PowerShell 5.1 command yourself. Runs in a fresh PowerShell / PowerShell 7 / cmd "
        "process and returns its real output and exit code. The user always sees the command and approves it first; "
        "high-risk commands are confirmed with the reason; security-weakening ones are refused.",
        {"command": "*the command", "shell": "powershell|pwsh|cmd", "folder": "folder to run it in"},
        "sensitive",
        _terminal_run,
    ),
    Tool(
        "system.get_installed_software",
        "List the apps installed on the PC (Start menu and installed programs).",
        {},
        "safe",
        lambda a, c: (
            "Find the apps installed on this PC",
            {
                "agent_type": "app_op",
                "tool": "application",
                "action": "list",
                "op": "installed",
                "args": {},
                "target": "installed apps",
                "purpose": {"kind": "installed"},
            },
        ),
    ),
    Tool(
        "software.find",
        "Find a software package in the Windows Package Manager (winget): exact id, publisher, installer address and checksum.",
        {"name": "*software name"},
        "safe",
        _top("sw_find", "read", _pkg_name, lambda a: f"Find {a['name']} in the Windows Package Manager", "sw_find"),
    ),
    Tool(
        "software.check_installed",
        "Check whether software is installed (winget's installed list and the PC's app list).",
        {"name": "*software name"},
        "safe",
        _top("sw_check", "read", _pkg_name, lambda a: f"Check whether {a['name']} is installed", "sw_check"),
    ),
    Tool(
        "software.version",
        "Which version of a program is installed (and whether a newer one is available).",
        {"name": "*software name"},
        "safe",
        _top("sw_version", "read", _pkg_name, lambda a: f"Which version of {a['name']} is installed", "sw_version"),
    ),
    Tool(
        "software.check_updates",
        "List the programs that have a newer version available (winget).",
        {},
        "safe",
        _top("sw_upgradable", "read", lambda a, c: {}, lambda a: "See which apps have updates", "sw_upgradable"),
    ),
    Tool(
        "windows_service.get_status",
        "Show a Windows service's state and start mode.",
        {"name": "*service name"},
        "safe",
        _top(
            "svc_status",
            "read",
            lambda a, c: {"name": _need(a, "name", "service name", 80)},
            lambda a: f"Check the {a['name']} service",
            "svc_status",
        ),
    ),
    # browser
    Tool(
        "browser.open",
        "Open the browser (optionally at a website) in the chosen browser profile.",
        {"url": "website address", "browser": "chrome|edge|firefox|brave", "profile": "profile name"},
        "safe",
        _browser_open,
        needs_browser=True,
    ),
    Tool(
        "browser.search",
        "Search Google or YouTube in the browser.",
        {
            "query": "*what to search for",
            "site": "google|youtube",
            "browser": "chrome|edge|firefox|brave",
            "profile": "profile name",
        },
        "safe",
        _browser_search,
        needs_browser=True,
    ),
    Tool(
        "browser.list_profiles",
        "List a browser's profiles.",
        {"browser": "*chrome|edge|firefox|brave"},
        "safe",
        _quick("browser_profiles", lambda a, c: {"browser": (_need(a, "browser", "browser")).lower()}),
    ),
    # the browser profile chosen in the chat ("browser automation"), driven by the NeuroDesk extension
    Tool(
        "browser.web_search",
        "Search the web (or YouTube, shops, flights, Upwork) in the chosen browser profile and list real results (up to 20).",
        {
            "query": "*what to search for",
            "engine": "google|youtube|shopping|flights|upwork",
            "max": "how many results (default 20 for the web)",
        },
        "safe",
        _bop("web_search", _search_args, lambda a: f'Search for "{a["query"]}"'),
    ),
    Tool(
        "browser.list_tabs",
        "List the open tabs (title, address, tab id, window id) in the chosen browser profile.",
        {},
        "safe",
        _bop("list_tabs", lambda a: {}, lambda a: "Show the open tabs"),
    ),
    Tool(
        "browser.new_tab",
        "Open a new tab, optionally at a web address.",
        {"url": "web address"},
        "safe",
        _bop("new_tab", lambda a: {"url": _web_url(a)} if a.get("url") else {}, lambda a: "Open a new tab"),
    ),
    Tool(
        "browser.navigate_tab",
        "Open a web address in the current tab (or a given tab).",
        {"url": "*web address", "tab_id": "tab id"},
        "safe",
        _bop(
            "navigate",
            lambda a: {"url": _web_url(a), **({"tab_id": _int_arg(a, "tab_id", "tab_id")} if a.get("tab_id") else {})},
            lambda a: f"Open {a['url']}",
        ),
    ),
    Tool(
        "browser.focus_tab",
        "Switch to a tab by its id (from browser.list_tabs).",
        {"tab_id": "*tab id"},
        "safe",
        _bop("focus_tab", lambda a: {"tab_id": _int_arg(a, "tab_id", "tab_id")}, lambda a: "Switch tab"),
    ),
    Tool(
        "browser.duplicate_tab",
        "Duplicate a tab.",
        {"tab_id": "*tab id"},
        "safe",
        _bop("duplicate_tab", lambda a: {"tab_id": _int_arg(a, "tab_id", "tab_id")}, lambda a: "Duplicate the tab"),
    ),
    Tool(
        "browser.pin_tab",
        "Pin a tab.",
        {"tab_id": "*tab id"},
        "safe",
        _bop("pin_tab", lambda a: {"tab_id": _int_arg(a, "tab_id", "tab_id")}, lambda a: "Pin the tab"),
    ),
    Tool(
        "browser.unpin_tab",
        "Unpin a tab.",
        {"tab_id": "*tab id"},
        "safe",
        _bop("unpin_tab", lambda a: {"tab_id": _int_arg(a, "tab_id", "tab_id")}, lambda a: "Unpin the tab"),
    ),
    Tool(
        "browser.close_tab",
        "Close ONE tab by id. Never closes the window: if it is the last tab, a new tab is opened first.",
        {"tab_id": "*tab id"},
        "safe",
        _bop("close_tab", lambda a: {"tab_id": _int_arg(a, "tab_id", "tab_id")}, lambda a: "Close the tab"),
    ),
    Tool(
        "browser.restore_closed_tab",
        "Reopen the most recently closed tab.",
        {},
        "safe",
        _bop("restore_closed_tab", lambda a: {}, lambda a: "Reopen the last closed tab"),
    ),
    Tool("browser.go_back", "Go back in the current tab.", {}, "safe", _bop("back", lambda a: {}, lambda a: "Go back")),
    Tool(
        "browser.go_forward",
        "Go forward in the current tab.",
        {},
        "safe",
        _bop("forward", lambda a: {}, lambda a: "Go forward"),
    ),
    Tool(
        "browser.refresh",
        "Reload the current tab.",
        {},
        "safe",
        _bop("refresh", lambda a: {}, lambda a: "Reload the page"),
    ),
    Tool(
        "browser.screenshot",
        "Screenshot the current browser tab and send it to the chat.",
        {},
        "sensitive",
        _bop("screenshot", lambda a: {}, lambda a: "Screenshot of the browser tab"),
    ),
    Tool(
        "browser.list_windows",
        "List the browser windows with their state (normal, minimized, maximized, fullscreen) and tab counts.",
        {},
        "safe",
        _bop("list_windows", lambda a: {}, lambda a: "Show the browser windows"),
    ),
    Tool(
        "browser.get_window_state",
        "The state of a browser window (default: the focused one).",
        {"window_id": "window id"},
        "safe",
        _bop(
            "get_window_state",
            lambda a: {"window_id": _int_arg(a, "window_id", "window_id")} if a.get("window_id") else {},
            lambda a: "Check the browser window",
        ),
    ),
    Tool(
        "browser.focus_window",
        "Bring a browser window to the front.",
        {"window_id": "window id"},
        "safe",
        _bop(
            "focus_window",
            lambda a: {"window_id": _int_arg(a, "window_id", "window_id")} if a.get("window_id") else {},
            lambda a: "Bring the browser to the front",
        ),
    ),
    Tool(
        "browser.minimize_window", "Minimize the browser window.", {"window_id": "window id"}, "safe", _bwin("minimize")
    ),
    Tool(
        "browser.maximize_window", "Maximize the browser window.", {"window_id": "window id"}, "safe", _bwin("maximize")
    ),
    Tool(
        "browser.restore_window",
        "Restore the browser window to its normal size.",
        {"window_id": "window id"},
        "safe",
        _bwin("restore"),
    ),
    Tool(
        "browser.toggle_fullscreen",
        "Put the browser window in or out of full screen (not the same as maximize; closes nothing).",
        {"enabled": "true to enter, false to exit", "window_id": "window id"},
        "safe",
        _fullscreen,
    ),
    Tool(
        "browser.close_window",
        "Close a whole browser WINDOW with all its tabs (other windows stay). Only when the user asked to close the window, not a tab.",
        {"window_id": "*window id"},
        "dangerous",
        _bop(
            "close_window",
            lambda a: {"window_id": _int_arg(a, "window_id", "window_id")},
            lambda a: "Close the browser window",
        ),
    ),
    # email
    Tool(
        "email.compose",
        "Open a drafted email in Gmail (does not send it).",
        {"to": "*address", "subject": "subject", "body": "message", "browser": "", "profile": ""},
        "sensitive",
        _email_compose,
        needs_browser=True,
    ),
    Tool(
        "email.send",
        "Send an email through Gmail in the browser. Always asks for confirmation first.",
        {"to": "*address", "subject": "subject", "body": "message", "browser": "", "profile": ""},
        "dangerous",
        _email_send,
        needs_browser=True,
    ),
    # screenshots, clipboard, media
    Tool(
        "screenshot.desktop",
        "Take a screenshot of the whole screen and send it to the chat.",
        {},
        "sensitive",
        _screenshot,
    ),
    Tool(
        "screenshot.application",
        "Bring an app to the front, screenshot it and send it to the chat.",
        {"app": "*app name"},
        "sensitive",
        _screenshot,
    ),
    Tool("clipboard.read", "Read the text on the PC's clipboard.", {}, "sensitive", _clipboard_read),
    Tool("clipboard.write", "Put text on the PC's clipboard.", {"text": "*text"}, "sensitive", _clipboard_write),
    Tool(
        "media.control",
        "Media keys: play/pause, next, previous, stop, volume.",
        {"key": "*play_pause|next|prev|stop|volume_up|volume_down|mute"},
        "safe",
        _media,
    ),
    # system
    Tool("system.info", "Show the PC's OS, CPU and memory.", {}, "safe", _sys("sys_info")),
    Tool("system.lock", "Lock the PC.", {}, "sensitive", _sys("sys_lock")),
    Tool("system.sleep", "Put the PC to sleep.", {}, "dangerous", _sys("sys_sleep")),
    Tool("system.restart", "Restart the PC.", {}, "critical", _sys("sys_restart")),
    Tool("system.shutdown", "Shut down the PC.", {}, "critical", _sys("sys_shutdown")),
    Tool("system.cancel_shutdown", "Cancel a pending shutdown or restart.", {}, "safe", _sys("sys_cancel")),
    Tool(
        "system.set_volume",
        "Set the PC's volume to a level from 0 to 100.",
        {"level": "*number 0-100"},
        "safe",
        _settings("sys_volume"),
    ),
    Tool(
        "system.set_brightness",
        "Set the laptop screen brightness from 0 to 100.",
        {"level": "*number 0-100"},
        "safe",
        _settings("sys_brightness"),
    ),
    Tool(
        "system.dark_mode",
        "Turn Windows dark mode on or off.",
        {"state": "*on|off"},
        "safe",
        _settings("sys_dark_mode"),
    ),
    Tool(
        "system.open_settings",
        "Open a Windows Settings page: display, sound, wifi, bluetooth, power, notifications, storage, windows update, or settings.",
        {"page": "*page name"},
        "safe",
        _settings("sys_settings_page"),
    ),
]

REGISTRY: Dict[str, Tool] = {t.name: t for t in _T}


def get(name: str) -> Optional[Tool]:
    return REGISTRY.get((name or "").strip())


def describe_for_llm() -> str:
    lines = []
    for t in _T:
        params = ", ".join(f"{k}{'' if v.startswith('*') else '?'}: {v.lstrip('*')}" for k, v in t.params.items() if v)
        lines.append(f"- {t.name}({params}) — {t.description}")
    return "\n".join(lines)


def build(name: str, arguments: Optional[dict], context: Optional[dict] = None) -> Tuple[str, dict]:
    """(label, plan) for a tool call, or ToolError. The plan records which tool made it and its risk floor."""
    tool = get(name)
    if tool is None:
        raise ToolError("UNKNOWN_TOOL", f"There is no tool called {name}.")
    args = {k: v for k, v in (arguments or {}).items() if isinstance(v, (str, int, float, bool)) and v != ""}
    for key in tool.required():
        if key not in args:
            raise ToolError("MISSING_ARGUMENT", f"{name} needs '{key}' ({tool.params[key].lstrip('*')}).")
    try:
        label, plan = tool.build(args, context or {})
    except HTTPException as exc:  # the quick-action templates validate with HTTPException
        raise ToolError("INVALID_ARGUMENTS", str(exc.detail))
    risk = tool.risk
    if name == "terminal.execute":
        risk = terminal_risk(str(args.get("command", "")))
    plan["registry_tool"] = name
    plan["arguments"] = {
        k: (v if not (isinstance(v, str) and len(v) > 500) else v[:500] + "…") for k, v in args.items()
    }
    plan["registry_risk"] = risk
    return label, plan


# ------------------------------------------------------------------ what to capture after a task

_BROWSER_WINDOW = {"chrome": "Google Chrome", "edge": "Edge", "firefox": "Mozilla Firefox", "brave": "Brave"}
_NO_SCREENSHOT_ACTIONS = {
    ("system", "screenshot"),
    ("system", "info"),
    ("system", "list_apps"),
    ("system", "lock"),
    ("system", "sleep"),
    ("system", "restart"),
    ("system", "shutdown"),
    ("system", "cancel"),
    ("system", "clipboard_read"),
    ("system", "clipboard_write"),
    ("browser", "list_profiles"),
    ("file", "send"),
    ("file", "fetch"),
    ("file", "search"),
    ("file", "list"),
    ("file", "zip"),
    ("file", "read"),
    ("application", "list"),
}


def screenshot_target(plan: dict) -> Optional[dict]:
    """What a task's result looks like on screen, for the screenshot taken after it: {"app": ..., "delay": ...},
    or None when there is nothing useful to show (a list, a file sent to the phone, the PC locked)."""
    tool, action = plan.get("tool"), plan.get("action")
    if (
        (tool, action) in _NO_SCREENSHOT_ACTIONS
        or tool in ("media",)
        or plan.get("then_send_file")
        or (plan.get("chained_from") and not plan.get("sequence"))
    ):
        return None
    if plan.get("agent_type") in ("file_send", "file_fetch", "media_action"):
        return None
    if plan.get("claude"):
        return {"app": "PowerShell" if plan.get("open_path") else "Claude", "delay": 3}
    if tool == "application" and action in ("open", "focus"):
        return {"app": plan.get("target") or ""}
    if tool == "application" and action in ("install", "uninstall"):
        return {"app": "Visual Studio Code"}
    if tool in ("browser", "email") and plan.get("browser"):
        return {"app": _BROWSER_WINDOW.get(plan["browser"], ""), "delay": 2}
    if tool == "browser":
        return {"app": "", "delay": 2}
    if tool == "powershell":
        return {"app": "PowerShell", "delay": 6 if plan.get("project_kind") else 1}
    if tool == "file" and action in ("open",):
        path = str(plan.get("open_path") or plan.get("target") or "")
        return {"app": path.rstrip("\\").rsplit("\\", 1)[-1] if path else ""}
    if tool == "file":
        return {"app": ""}
    if tool == "application":
        return {"app": plan.get("target") or ""}
    return None
