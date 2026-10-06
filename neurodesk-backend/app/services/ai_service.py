import json
import logging
import os
import re
from typing import Optional
from openai import BadRequestError, OpenAI
from app.core.config import settings

_DESTRUCTIVE_PATTERN = re.compile(
    r'(Remove-Item|del\s|rd\s+/s|format\s|diskpart|shutdown|restart|reboot|reg\s+delete|Clear-|wipe|rmdir)',
    re.IGNORECASE
)


log = logging.getLogger("neurodesk.ai")
_client = None


def _get_groq_client():
    """One shared client. Short timeout and a single retry so a slow or failing Groq can never
    hold a command request for minutes (the OpenAI defaults are a 10 minute timeout, 2 retries)."""
    global _client
    api_key = settings.GROQ_API_KEY or os.environ.get("GROQ_API_KEY")
    if not api_key:
        return None
    if _client is None:
        _client = OpenAI(api_key=api_key, base_url="https://api.groq.com/openai/v1", timeout=25.0, max_retries=1)
    return _client


def llm_json(messages: list, max_tokens: int = 2048, temperature: float = 0.1) -> Optional[str]:
    """Asks the model for a JSON object and returns its text, or None if it can't answer.
    Retries once when Groq reports it failed to produce valid JSON (gpt-oss does this
    occasionally); other errors are logged instead of being silently swallowed."""
    client = _get_groq_client()
    if not client:
        return None
    extra = {"reasoning_effort": settings.GROQ_REASONING_EFFORT} if "gpt-oss" in settings.GROQ_MODEL else {}
    for attempt in (1, 2):
        try:
            response = client.chat.completions.create(
                messages=messages,
                model=settings.GROQ_MODEL,
                response_format={"type": "json_object"},
                max_tokens=max_tokens,
                temperature=temperature,
                **extra,
            )
            return response.choices[0].message.content
        except BadRequestError as exc:
            log.warning("Groq could not produce valid JSON (attempt %d): %s", attempt, str(exc)[:200])
        except Exception as exc:
            log.error("Groq request failed: %s: %s", type(exc).__name__, str(exc)[:200])
            return None
    return None


PLANNER_SYSTEM_PROMPT = """You are NeuroDesk AI — an intelligent Windows desktop automation planner.

Your job is to convert the user's natural language command into a structured execution plan.

You MUST output ONLY a valid JSON object with no markdown, no code blocks, no extra text.

The JSON must follow this exact schema:
{
  "tool": "powershell" | "browser" | "email" | "file" | "application" | "system" | "media" | "general",
  "action": "<specific action>",
  "target": "<what to act on>",
  "steps": ["step 1", "step 2", ...],
  "powershell_command": "<full PowerShell script to execute this task>",
  "requires_confirmation": false,
  "agent_type": "powershell" | "media_action" | "file_fetch" | "open_app" | "close_app" | "browser_open" | "system_command"
}

Guidelines:
- Use `winget install --id <PackageId> -e --accept-package-agreements --accept-source-agreements` for software installation.
  After installation, always append this PATH refresh step:
  `$env:Path = [System.Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [System.Environment]::GetEnvironmentVariable('Path','User')`
- Use `Start-Process` to open applications by name or path. Set agent_type to "open_app" and target to the exe name.
- Use `Stop-Process -Name "..." -Force` to close applications. Set agent_type to "close_app".
- For browser tasks use `Start-Process` for the URL. Set agent_type to "browser_open".
- Use `Send-MailMessage` or MAPI for emails.
- Use `Get-ChildItem`, `Copy-Item`, `Move-Item` for file tasks.
- For file retrieval (get/find/send me a file), set agent_type to "file_fetch", target to the filename/query, and include a "drives" field listing drives to search (e.g. ["C:", "D:"]). Set powershell_command to empty string.
- For media control (play, pause, stop, next, previous, volume up/down, mute), set agent_type to "media_action" and target to the action name: "play_pause", "next", "prev", "stop", "volume_up", "volume_down", "mute". Set powershell_command to empty.
- PATHS: never invent a user name or use placeholders such as <User>, <username>, USERNAME or YourName. The script runs on the user's own PC, so use `$env:USERPROFILE` (for example "$env:USERPROFILE\\Desktop", "$env:USERPROFILE\\Documents", "$env:USERPROFILE\\Downloads") inside DOUBLE quotes. Scripts must work in Windows PowerShell 5.1.
- Use `shutdown /s /t 5` for shutdown, `shutdown /r /t 5` for restart.
- For searches, use `Get-ChildItem -Recurse -Filter "*.ext"`.
- Set requires_confirmation to true for any command involving: Remove-Item, del, rd /s, format, diskpart, shutdown, restart, reg delete, Clear-, or any destructive operation.

Always produce a safe, complete PowerShell script that accomplishes the user's request. For media_action and file_fetch, leave powershell_command as an empty string.
"""


# A made-up profile folder such as C:\Users\<User>\ , C:\Users\USERNAME\ or C:\Users\%USERNAME%\
_FAKE_PROFILE = r"C:\\Users\\(?:<[^>\\]*>|%USERNAME%|\$env:USERNAME|USERNAME|UserName|username|YourUsername|YourName|User|user)"


def fix_user_paths(script: str) -> str:
    """Repairs scripts where the model invented the Windows profile folder, by pointing them at
    the real one ($env:USERPROFILE). `$env:` only expands inside double quotes, so a single-quoted
    string that contains the placeholder is converted to a double-quoted one."""
    if not script or not re.search(_FAKE_PROFILE, script):
        return script

    def single_quoted(m):
        inner = re.sub(_FAKE_PROFILE, lambda _m: "$env:USERPROFILE", m.group(1))
        inner = inner.replace("`", "``").replace('"', '`"')
        return '"' + inner + '"'

    script = re.sub(r"'([^']*" + _FAKE_PROFILE + r"[^']*)'", single_quoted, script)
    return re.sub(_FAKE_PROFILE, lambda _m: "$env:USERPROFILE", script)


def generate_execution_plan(command: str) -> str:
    """Use Groq LLM to generate a structured execution plan for the given command."""
    plan_str = llm_json([
        {"role": "system", "content": PLANNER_SYSTEM_PROMPT},
        {"role": "user", "content": command},
    ])
    if plan_str:
        # Ensure requires_confirmation is set for destructive powershell
        try:
            plan = json.loads(plan_str)
            ps = plan.get("powershell_command", "")
            if ps and _DESTRUCTIVE_PATTERN.search(ps):
                plan["requires_confirmation"] = True
            return json.dumps(plan)
        except Exception:
            return plan_str

    return _rule_based_plan(command)


_PATH_REFRESH = (
    "$env:Path = [System.Environment]::GetEnvironmentVariable('Path','Machine') + ';' + "
    "[System.Environment]::GetEnvironmentVariable('Path','User')"
)

_MEDIA_KEYS = {
    "play": "play_pause", "pause": "play_pause", "play_pause": "play_pause",
    "next": "next", "skip": "next",
    "previous": "prev", "prev": "prev", "back": "prev",
    "stop": "stop",
    "volume up": "volume_up", "louder": "volume_up",
    "volume down": "volume_down", "quieter": "volume_down",
    "mute": "mute", "unmute": "mute",
}


def _rule_based_plan(command: str) -> str:
    """Fallback rule-based planner when LLM is unavailable."""
    text = command.strip()
    lower = text.lower()

    # Media control
    for phrase, action in _MEDIA_KEYS.items():
        if phrase in lower:
            return json.dumps({
                "tool": "media", "action": action, "target": action,
                "agent_type": "media_action",
                "steps": [f"Send media key: {action}"],
                "powershell_command": "",
                "requires_confirmation": False,
            })

    # System info questions (OS, RAM, CPU, disk, installed apps) — route to
    # tool=system/action=info so the backend can answer straight from the
    # cached SystemInventory instead of dispatching to the device at all
    # (see app/api/commands.py _try_answer_from_inventory). Without this
    # rule, these questions fell through to the generic "general" bucket and
    # never got the inventory short-circuit whenever the LLM planner isn't
    # configured (no API key) and this fallback is doing the planning.
    _SYSTEM_INFO_PHRASES = (
        "operating system", "what os", "which os", "windows version",
        "how much ram", "how much memory", "memory do i have", "ram do i have",
        "cpu do i have", "how many cores", "disk space", "storage do i have",
        "system info", "system information", "my specs", "installed apps",
        "installed applications", "installed programs", "what's my os", "whats my os",
    )
    if any(p in lower for p in _SYSTEM_INFO_PHRASES):
        return json.dumps({
            "tool": "system", "action": "info", "target": text,
            "agent_type": "powershell",
            "steps": ["Read cached system inventory"],
            "powershell_command": "",
            "requires_confirmation": False,
        })

    # File retrieval (fetch/get/send me a file)
    if any(w in lower for w in ("get me", "give me", "send me", "find me", "fetch", "retrieve")):
        drives = ["C:", "D:", "E:", "F:"]
        return json.dumps({
            "tool": "file", "action": "fetch", "target": text,
            "agent_type": "file_fetch",
            "drives": drives,
            "steps": ["Search across drives", "Upload file to backend"],
            "powershell_command": "",
            "requires_confirmation": False,
        })

    if "email" in lower and ("send" in lower or "mail" in lower):
        return json.dumps({
            "tool": "email", "action": "send", "target": text,
            "agent_type": "powershell",
            "steps": ["Compose email", "Send via Outlook"],
            "powershell_command": 'Start-Process "outlook.exe"',
            "requires_confirmation": False,
        })
    if "chrome" in lower or ("open" in lower and "browser" in lower):
        return json.dumps({
            "tool": "browser", "action": "open", "target": "Chrome",
            "agent_type": "open_app",
            "steps": ["Launch Chrome browser"],
            "powershell_command": 'Start-Process "chrome.exe"',
            "requires_confirmation": False,
        })
    if "firefox" in lower:
        return json.dumps({
            "tool": "browser", "action": "open", "target": "Firefox",
            "agent_type": "open_app",
            "steps": ["Launch Firefox browser"],
            "powershell_command": 'Start-Process "firefox.exe"',
            "requires_confirmation": False,
        })
    if "vs code" in lower or "vscode" in lower or "visual studio code" in lower:
        return json.dumps({
            "tool": "application", "action": "open", "target": "VS Code",
            "agent_type": "open_app",
            "steps": ["Launch Visual Studio Code"],
            "powershell_command": 'Start-Process "code"',
            "requires_confirmation": False,
        })
    if "open" in lower:
        target = text
        return json.dumps({
            "tool": "application", "action": "open", "target": target,
            "agent_type": "open_app",
            "steps": [f"Launch {target}"],
            "powershell_command": f'Start-Process "{target}"',
            "requires_confirmation": False,
        })
    if "close" in lower or "kill" in lower:
        target = text.lower().replace("close", "").replace("kill", "").strip()
        return json.dumps({
            "tool": "application", "action": "close", "target": target,
            "agent_type": "close_app",
            "steps": [f"Close {target}"],
            "powershell_command": f'Stop-Process -Name "{target}" -Force -ErrorAction SilentlyContinue',
            "requires_confirmation": False,
        })
    if "install" in lower:
        pkg = text.replace("install", "").strip()
        ps = (
            f'winget install "{pkg}" --accept-package-agreements --accept-source-agreements -e; '
            + _PATH_REFRESH
        )
        return json.dumps({
            "tool": "application", "action": "install", "target": pkg,
            "agent_type": "powershell",
            "steps": [f"Install {pkg} via winget", "Refresh PATH"],
            "powershell_command": ps,
            "requires_confirmation": False,
        })
    if "search" in lower or "find" in lower:
        return json.dumps({
            "tool": "file", "action": "search", "target": text,
            "agent_type": "powershell",
            "steps": ["Search filesystem"],
            "powershell_command": 'Get-ChildItem -Path $env:USERPROFILE -Recurse -ErrorAction SilentlyContinue | Select-Object FullName',
            "requires_confirmation": False,
        })
    if "shutdown" in lower:
        return json.dumps({
            "tool": "system", "action": "shutdown", "target": "PC",
            "agent_type": "powershell",
            "steps": ["Shutdown the computer"],
            "powershell_command": "shutdown /s /t 5",
            "requires_confirmation": True,
        })
    if "restart" in lower or "reboot" in lower:
        return json.dumps({
            "tool": "system", "action": "restart", "target": "PC",
            "agent_type": "powershell",
            "steps": ["Restart the computer"],
            "powershell_command": "shutdown /r /t 5",
            "requires_confirmation": True,
        })

    return json.dumps({
        "tool": "general", "action": "execute", "target": text,
        "agent_type": "powershell",
        "steps": [text],
        "powershell_command": f"Write-Host 'Executing: {text}'",
        "requires_confirmation": False,
    })
