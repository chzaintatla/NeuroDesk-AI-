import json
import logging
import os
import re
import time
from typing import Optional
from openai import BadRequestError, NotFoundError, OpenAI, PermissionDeniedError, RateLimitError
from app.core.config import settings
from app.services import openai_client

_DESTRUCTIVE_PATTERN = re.compile(
    r"(Remove-Item|del\s|rd\s+/s|format\s|diskpart|shutdown|restart|reboot|reg\s+delete|Clear-|wipe|rmdir)",
    re.IGNORECASE,
)


log = logging.getLogger("neurodesk.ai")
_client = None
last_error = ""  # why the last llm_json call returned None: "no_key" | "rate_limited" | "timeout" | "error"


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


RATE_COOLDOWN = 20.0  # seconds a rate-limited model is left alone when Groq does not say how long
UNAVAILABLE_COOLDOWN = 3600.0  # a model the key cannot use (404 / 403) is not asked again for an hour
TIMEOUT_COOLDOWN = (
    8.0  # seconds a model that just timed out is left alone, so the next commands are not each held for a full timeout
)
_cool: dict = {}  # model -> time.monotonic() until which it is skipped
_cool_why: dict = {}


def _retry_after(exc) -> float:
    """How long Groq asked us to wait (its Retry-After header), held to 2..60 seconds; RATE_COOLDOWN when it does not say."""
    try:
        return max(2.0, min(60.0, float(exc.response.headers.get("retry-after"))))
    except Exception:
        return RATE_COOLDOWN


TOTAL_BUDGET = 30.0  # seconds one llm_json call may take in all, across every model it tries (it was unbounded: 25 s x 2 tries x 4 models)
CALL_TIMEOUT = 20.0  # seconds for one request when the caller gives no timeout of its own
MIN_CALL = 3.0  # a model is not tried with less than this left


def _openai_json(messages: list, max_tokens: int, timeout: Optional[float], budget: Optional[float]) -> Optional[str]:
    """llm_json on OpenAI (JSON mode). last_error keeps the old words (rate_limited, timeout, error) and adds the new ones."""
    global last_error
    msgs = list(messages)
    if not any("json" in str(m.get("content", "")).lower() for m in msgs):  # JSON mode requires the word in the prompt
        msgs.insert(0, {"role": "system", "content": "Reply with one JSON object."})
    try:
        res = openai_client.chat_sync(
            msgs,
            json_mode=True,
            max_tokens=max_tokens,
            purpose="json",
            timeout=timeout,
            budget=budget or TOTAL_BUDGET + 10,
        )
    except openai_client.OpenAIError as exc:
        last_error = (
            exc.code
            if exc.code in ("invalid_key", "insufficient_quota", "unsupported_model", "network", "no_key")
            else openai_client.LEGACY.get(exc.code, "error")
        )
        return None
    except Exception as exc:
        log.error("OpenAI call failed: %s", openai_client.scrub(exc))
        last_error = "error"
        return None
    last_error = ""
    return res.text or None


def llm_json(
    messages: list,
    max_tokens: int = 2048,
    temperature: float = 0.1,
    timeout: Optional[float] = None,
    models: Optional[list] = None,
    budget: Optional[float] = None,
) -> Optional[str]:
    """Asks the model for a JSON object and returns its text, or None if it can't answer.
    Retries once when Groq reports it failed to produce valid JSON (gpt-oss does this
    occasionally); other errors are logged instead of being silently swallowed. The whole call, over all models, stays within `budget`
    seconds (TOTAL_BUDGET by default), and one request within `timeout` (CALL_TIMEOUT by default)."""
    global last_error
    if openai_client.enabled():  # OpenAI is the main model; Groq below is only used when there is no OpenAI key
        return _openai_json(messages, max_tokens, timeout, budget)
    client = _get_groq_client()
    if not client:
        last_error = "no_key"
        return None
    last_error = "error"
    models = models or (
        [settings.GROQ_MODEL]
        + [
            m.strip()
            for m in (settings.GROQ_FALLBACK_MODELS or "").split(",")
            if m.strip() and m.strip() != settings.GROQ_MODEL
        ]
    )
    deadline = time.monotonic() + (budget or TOTAL_BUDGET)
    for model in models:
        wait = _cool.get(model, 0) - time.monotonic()
        if (
            wait > 0
        ):  # this model just said "too many requests" (or timed out): skip it instead of waiting for the same answer again
            last_error = {"rate_limited": "rate_limited", "unavailable": "error"}.get(_cool_why.get(model), "timeout")
            continue
        extra = {"reasoning_effort": settings.GROQ_REASONING_EFFORT} if "gpt-oss" in model else {}
        for attempt in (1, 2):
            left = deadline - time.monotonic()
            if left < MIN_CALL:  # out of time: report why instead of holding the chat any longer
                last_error = "timeout" if last_error == "error" else last_error
                return None
            try:
                response = client.with_options(
                    timeout=min(timeout or CALL_TIMEOUT, left), max_retries=0
                ).chat.completions.create(
                    messages=messages,
                    model=model,
                    response_format={"type": "json_object"},
                    max_tokens=max_tokens,
                    temperature=temperature,
                    **extra,
                )
                return response.choices[0].message.content
            except BadRequestError as exc:
                log.warning("Groq (%s) could not produce valid JSON (attempt %d): %s", model, attempt, str(exc)[:200])
            except RateLimitError as exc:
                log.warning("Groq model %s is rate limited, trying the next model: %s", model, str(exc)[:120])
                last_error = "rate_limited"
                _cool[model], _cool_why[model] = time.monotonic() + _retry_after(exc), "rate_limited"
                break
            except (NotFoundError, PermissionDeniedError) as exc:
                log.warning(
                    "Groq model %s is not available to this key, leaving it out for an hour: %s", model, str(exc)[:120]
                )
                _cool[model], _cool_why[model] = time.monotonic() + UNAVAILABLE_COOLDOWN, "unavailable"
                break
            except Exception as exc:
                log.error("Groq request failed (%s): %s: %s", model, type(exc).__name__, str(exc)[:200])
                last_error = (
                    "timeout" if "timeout" in type(exc).__name__.lower() or "timed out" in str(exc).lower() else "error"
                )
                if last_error == "timeout":
                    _cool[model], _cool_why[model] = time.monotonic() + TIMEOUT_COOLDOWN, "timeout"
                break
    return None


PLANNER_SYSTEM_PROMPT = """You are NeuroDesk Ai — an intelligent Windows desktop automation planner.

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
_FAKE_PROFILE = (
    r"C:\\Users\\(?:<[^>\\]*>|%USERNAME%|\$env:USERNAME|USERNAME|UserName|username|YourUsername|YourName|User|user)"
)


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
    plan_str = llm_json(
        [
            {"role": "system", "content": PLANNER_SYSTEM_PROMPT},
            {"role": "user", "content": command},
        ]
    )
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
    "play": "play_pause",
    "pause": "play_pause",
    "play_pause": "play_pause",
    "next": "next",
    "skip": "next",
    "previous": "prev",
    "prev": "prev",
    "back": "prev",
    "stop": "stop",
    "volume up": "volume_up",
    "louder": "volume_up",
    "volume down": "volume_down",
    "quieter": "volume_down",
    "mute": "mute",
    "unmute": "mute",
}


def _rule_based_plan(command: str) -> str:
    """Fallback rule-based planner when LLM is unavailable."""
    text = command.strip()
    lower = text.lower()

    # Media control
    for phrase, action in _MEDIA_KEYS.items():
        if phrase in lower:
            return json.dumps(
                {
                    "tool": "media",
                    "action": action,
                    "target": action,
                    "agent_type": "media_action",
                    "steps": [f"Send media key: {action}"],
                    "powershell_command": "",
                    "requires_confirmation": False,
                }
            )

    # System info questions (OS, RAM, CPU, disk, installed apps) — route to
    # tool=system/action=info so the backend can answer straight from the
    # cached SystemInventory instead of dispatching to the device at all
    # (see app/api/commands.py _try_answer_from_inventory). Without this
    # rule, these questions fell through to the generic "general" bucket and
    # never got the inventory short-circuit whenever the LLM planner isn't
    # configured (no API key) and this fallback is doing the planning.
    _SYSTEM_INFO_PHRASES = (
        "operating system",
        "what os",
        "which os",
        "windows version",
        "how much ram",
        "how much memory",
        "memory do i have",
        "ram do i have",
        "cpu do i have",
        "how many cores",
        "disk space",
        "storage do i have",
        "system info",
        "system information",
        "my specs",
        "installed apps",
        "installed applications",
        "installed programs",
        "what's my os",
        "whats my os",
    )
    if any(p in lower for p in _SYSTEM_INFO_PHRASES):
        return json.dumps(
            {
                "tool": "system",
                "action": "info",
                "target": text,
                "agent_type": "powershell",
                "steps": ["Read cached system inventory"],
                "powershell_command": "",
                "requires_confirmation": False,
            }
        )

    # File retrieval (fetch/get/send me a file)
    if any(w in lower for w in ("get me", "give me", "send me", "find me", "fetch", "retrieve")):
        drives = ["C:", "D:", "E:", "F:"]
        return json.dumps(
            {
                "tool": "file",
                "action": "fetch",
                "target": text,
                "agent_type": "file_fetch",
                "drives": drives,
                "steps": ["Search across drives", "Upload file to backend"],
                "powershell_command": "",
                "requires_confirmation": False,
            }
        )

    if "email" in lower and ("send" in lower or "mail" in lower):
        return json.dumps(
            {
                "tool": "email",
                "action": "send",
                "target": text,
                "agent_type": "powershell",
                "steps": ["Compose email", "Send via Outlook"],
                "powershell_command": 'Start-Process "outlook.exe"',
                "requires_confirmation": False,
            }
        )
    if "chrome" in lower or ("open" in lower and "browser" in lower):
        return json.dumps(
            {
                "tool": "browser",
                "action": "open",
                "target": "Chrome",
                "agent_type": "open_app",
                "steps": ["Launch Chrome browser"],
                "powershell_command": 'Start-Process "chrome.exe"',
                "requires_confirmation": False,
            }
        )
    if "firefox" in lower:
        return json.dumps(
            {
                "tool": "browser",
                "action": "open",
                "target": "Firefox",
                "agent_type": "open_app",
                "steps": ["Launch Firefox browser"],
                "powershell_command": 'Start-Process "firefox.exe"',
                "requires_confirmation": False,
            }
        )
    if "vs code" in lower or "vscode" in lower or "visual studio code" in lower:
        return json.dumps(
            {
                "tool": "application",
                "action": "open",
                "target": "VS Code",
                "agent_type": "open_app",
                "steps": ["Launch Visual Studio Code"],
                "powershell_command": 'Start-Process "code"',
                "requires_confirmation": False,
            }
        )
    if "open" in lower:
        target = text
        return json.dumps(
            {
                "tool": "application",
                "action": "open",
                "target": target,
                "agent_type": "open_app",
                "steps": [f"Launch {target}"],
                "powershell_command": f'Start-Process "{target}"',
                "requires_confirmation": False,
            }
        )
    if "close" in lower or "kill" in lower:
        target = text.lower().replace("close", "").replace("kill", "").strip()
        return json.dumps(
            {
                "tool": "application",
                "action": "close",
                "target": target,
                "agent_type": "close_app",
                "steps": [f"Close {target}"],
                "powershell_command": f'Stop-Process -Name "{target}" -Force -ErrorAction SilentlyContinue',
                "requires_confirmation": False,
            }
        )
    if "install" in lower:
        pkg = text.replace("install", "").strip()
        ps = f'winget install "{pkg}" --accept-package-agreements --accept-source-agreements -e; ' + _PATH_REFRESH
        return json.dumps(
            {
                "tool": "application",
                "action": "install",
                "target": pkg,
                "agent_type": "powershell",
                "steps": [f"Install {pkg} via winget", "Refresh PATH"],
                "powershell_command": ps,
                "requires_confirmation": False,
            }
        )
    if "search" in lower or "find" in lower:
        return json.dumps(
            {
                "tool": "file",
                "action": "search",
                "target": text,
                "agent_type": "powershell",
                "steps": ["Search filesystem"],
                "powershell_command": "Get-ChildItem -Path $env:USERPROFILE -Recurse -ErrorAction SilentlyContinue | Select-Object FullName",
                "requires_confirmation": False,
            }
        )
    if "shutdown" in lower:
        return json.dumps(
            {
                "tool": "system",
                "action": "shutdown",
                "target": "PC",
                "agent_type": "powershell",
                "steps": ["Shutdown the computer"],
                "powershell_command": "shutdown /s /t 5",
                "requires_confirmation": True,
            }
        )
    if "restart" in lower or "reboot" in lower:
        return json.dumps(
            {
                "tool": "system",
                "action": "restart",
                "target": "PC",
                "agent_type": "powershell",
                "steps": ["Restart the computer"],
                "powershell_command": "shutdown /r /t 5",
                "requires_confirmation": True,
            }
        )

    return json.dumps(
        {
            "tool": "general",
            "action": "execute",
            "target": text,
            "agent_type": "powershell",
            "steps": [text],
            "powershell_command": f"Write-Host 'Executing: {text}'",
            "requires_confirmation": False,
        }
    )
