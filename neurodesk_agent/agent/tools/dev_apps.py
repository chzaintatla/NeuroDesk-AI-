"""ApplicationRegistry for AI coding apps: Antigravity, Claude (desktop app) and Claude Code (CLI).

Only documented, supported interfaces are used:
- Antigravity IDE ships a VS Code-style command line (bin/antigravity-ide): `<folder>` opens a folder, and
  `chat -m agent -r "<prompt>"` starts an agent chat with that prompt in the last active window. It does not
  report progress back, so progress is judged from the project's files (`changes`) and its window.
- Claude desktop (a Microsoft Store app) is launched by its app id. It has no command line for folders or
  prompts; Claude Code's documented `claude --desktop` opens the desktop app on a folder when the CLI is installed.
- Claude Code (`claude` CLI) runs a prompt headless (`-p --output-format stream-json`), streams its progress,
  can resume a session (`-r`), and hands every permission prompt to an MCP tool (`--permission-prompt-tool`),
  which NeuroDesk relays to the user's phone (agent/mcp_approve.py).

Processes are started with argument lists (never a shell string), and folders are checked before use.
"""
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path
from typing import Callable, Optional

from agent.services import stop_control

_LOCAL = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local")
_ANTIGRAVITY_DIR = _LOCAL / "Programs" / "Antigravity IDE"
_BLOCKED_ROOTS = [Path(os.environ.get("SystemRoot") or r"C:\Windows")]


# ---------------------------------------------------------------- detection

def _ps(script: str, timeout: int = 20) -> str:
    try:
        r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script], capture_output=True, text=True, timeout=timeout)
        return r.stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def _antigravity() -> dict:
    exe = _ANTIGRAVITY_DIR / "Antigravity IDE.exe"
    cli_js = _ANTIGRAVITY_DIR / "resources" / "app" / "out" / "cli.js"
    return {"installed": exe.exists(), "exe": str(exe) if exe.exists() else None,
            "cli": str(cli_js) if cli_js.exists() else None, "process": "Antigravity IDE"}


def _claude_desktop_app_id() -> Optional[str]:
    out = _ps("Get-StartApps | Where-Object { $_.Name -eq 'Claude' } | Select-Object -First 1 -ExpandProperty AppID")
    return out or None


def _claude_code_cli() -> Optional[str]:
    for candidate in (shutil.which("claude"), str(Path.home() / ".local" / "bin" / "claude.exe"),
                      str(Path(os.environ.get("APPDATA", "")) / "npm" / "claude.cmd")):
        if candidate and Path(candidate).exists():
            return candidate
    return None


def window_titles(process_name: str) -> list:
    """Titles of the visible windows of a running app (how "is the project open?" is checked)."""
    if not re.fullmatch(r"[A-Za-z0-9 ._-]{1,60}", process_name):
        return []
    out = _ps(f"Get-Process -Name '{process_name}' -ErrorAction SilentlyContinue | Where-Object {{ $_.MainWindowTitle }} | "
              "Select-Object -ExpandProperty MainWindowTitle")
    return [t for t in out.splitlines() if t.strip()]


def detect() -> dict:
    ag = _antigravity()
    claude_id = _claude_desktop_app_id()
    cli = _claude_code_cli()
    return {
        "antigravity": {**ag, "running": bool(window_titles("Antigravity IDE")), "windows": window_titles("Antigravity IDE"),
                        "can_open_folder": bool(ag["cli"]), "can_run_prompt": bool(ag["cli"]), "reports_progress": False,
                        "relays_permissions": False},
        "claude_desktop": {"installed": bool(claude_id), "app_id": claude_id, "running": bool(window_titles("claude")),
                           "can_open_folder": bool(cli), "can_run_prompt": False, "reports_progress": False, "relays_permissions": False},
        "claude_code": {"installed": bool(cli), "cli": cli, "can_open_folder": bool(cli), "can_run_prompt": bool(cli),
                        "reports_progress": bool(cli), "relays_permissions": bool(cli)},
    }


# ---------------------------------------------------------------- folders

def check_folder(folder: str) -> Path:
    p = Path(folder).expanduser()
    if not p.is_absolute():
        raise ValueError("Give the full folder path, e.g. F:\\Projects\\shop.")
    p = p.resolve()
    if not p.is_dir():
        raise ValueError(f"No such folder: {p}")
    if any(p == r or r in p.parents for r in _BLOCKED_ROOTS) or p == Path(p.anchor):
        raise ValueError("NeuroDesk does not open system folders or whole drives as a project.")
    return p


def find_folders(name: str, limit: int = 8) -> list:
    """Folders called `name` (case-insensitive) in the usual places, three levels deep. For "open my shop project"."""
    name = name.strip().lower()
    if not name or not re.fullmatch(r"[\w .()+-]{1,80}", name):
        return []
    roots = [Path.home() / d for d in ("Desktop", "Documents", "Downloads", "source", "projects", "Projects")]
    roots += [Path(f"{d}:\\") for d in "DEFGH" if Path(f"{d}:\\").exists()]
    found = []
    skip = {"node_modules", ".git", "AppData", "Windows", "Program Files", "Program Files (x86)", "$Recycle.Bin", ".venv", "build", "dist"}
    for root in roots:
        stack = [(root, 0)]
        while stack and len(found) < limit:
            here, depth = stack.pop()
            try:
                entries = [e for e in here.iterdir() if e.is_dir() and e.name not in skip and not e.name.startswith(".")]
            except OSError:
                continue
            for e in entries:
                if e.name.lower() == name and str(e) not in found:
                    found.append(str(e))
                if depth < 2:
                    stack.append((e, depth + 1))
    return found[:limit]


def snapshot(folder: Path, limit: int = 5000) -> dict:
    """File -> modified time, for "what has the agent changed so far?"."""
    out = {}
    skip = {"node_modules", ".git", ".venv", "build", "dist", ".dart_tool", "__pycache__"}
    for dirpath, dirnames, filenames in os.walk(folder):
        dirnames[:] = [d for d in dirnames if d not in skip]
        for f in filenames:
            full = os.path.join(dirpath, f)
            try:
                out[os.path.relpath(full, folder)] = os.path.getmtime(full)
            except OSError:
                pass
            if len(out) >= limit:
                return out
    return out


def changes_since(folder: Path, since: float) -> list:
    return sorted(rel for rel, mtime in snapshot(folder).items() if mtime > since)[:200]


# ---------------------------------------------------------------- opening

def _verify_window(process: str, needle: str, seconds: int = 20) -> tuple:
    end = time.time() + seconds
    titles = []
    while time.time() < end:
        titles = window_titles(process)
        if any(needle.lower() in t.lower() for t in titles):
            return True, titles
        time.sleep(1)
    return False, titles


def open_app(app: str) -> dict:
    info = detect()
    if app == "antigravity":
        a = info["antigravity"]
        if not a["installed"]:
            return {"ok": False, "code": "not_installed", "error": "Antigravity is not installed on this PC."}
        subprocess.Popen([a["exe"]], close_fds=True)
        ok, titles = _verify_window("Antigravity IDE", "", 20)
        return {"ok": True, "verified": ok, "windows": titles}
    if app == "claude_desktop":
        c = info["claude_desktop"]
        if not c["installed"]:
            return {"ok": False, "code": "not_installed", "error": "The Claude desktop app is not installed on this PC."}
        subprocess.Popen(["explorer.exe", f"shell:AppsFolder\\{c['app_id']}"], close_fds=True)
        ok, titles = _verify_window("claude", "", 20)
        return {"ok": True, "verified": ok, "windows": titles}
    return {"ok": False, "code": "unsupported", "error": f"Unknown app: {app}"}


def open_folder(app: str, folder: str) -> dict:
    try:
        path = check_folder(folder)
    except ValueError as exc:
        return {"ok": False, "code": "bad_folder", "error": str(exc)}
    info = detect()
    if app == "antigravity":
        a = info["antigravity"]
        if not a["cli"]:
            return {"ok": False, "code": "not_installed", "error": "Antigravity (with its command line) is not installed on this PC."}
        env = {**os.environ, "ELECTRON_RUN_AS_NODE": "1"}
        subprocess.Popen([a["exe"], a["cli"], str(path)], env=env, close_fds=True)
        ok, titles = _verify_window("Antigravity IDE", path.name, 25)
        return {"ok": True, "verified": ok, "folder": str(path), "windows": titles,
                "note": None if ok else f"Antigravity started, but no window titled with \"{path.name}\" appeared yet."}
    if app in ("claude_desktop", "claude_code"):
        cli = info["claude_code"]["cli"]
        if not cli:
            return {"ok": False, "code": "unsupported",
                    "error": "The Claude desktop app has no way to open a folder from another program. Install Claude Code "
                             "(the `claude` command) and NeuroDesk can open the project in Claude with `claude --desktop`."}
        r = subprocess.run([cli, "--desktop"], cwd=str(path), capture_output=True, text=True, timeout=60)
        ok, titles = _verify_window("claude", "", 20)
        return {"ok": r.returncode == 0, "verified": ok, "folder": str(path), "windows": titles,
                "error": None if r.returncode == 0 else (r.stderr or r.stdout)[:400]}
    return {"ok": False, "code": "unsupported", "error": f"Unknown app: {app}"}


# ---------------------------------------------------------------- prompts

def antigravity_prompt(folder: str, prompt: str) -> dict:
    """Starts an agent chat in Antigravity with the prompt (its documented `chat` command). Antigravity does not
    tell other programs how the work goes, so the result lists what is known: submitted, the window, and a file
    snapshot time to compare against later (`changes`)."""
    try:
        path = check_folder(folder)
    except ValueError as exc:
        return {"ok": False, "code": "bad_folder", "error": str(exc)}
    a = detect()["antigravity"]
    if not a["cli"]:
        return {"ok": False, "code": "not_installed", "error": "Antigravity (with its command line) is not installed on this PC."}
    since = time.time()
    env = {**os.environ, "ELECTRON_RUN_AS_NODE": "1"}
    r = subprocess.run([a["exe"], a["cli"], "chat", "-m", "agent", "-r", prompt], cwd=str(path), env=env,
                       capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        return {"ok": False, "code": "error", "error": (r.stderr or r.stdout or "Antigravity refused the prompt.")[:400]}
    ok, titles = _verify_window("Antigravity IDE", path.name, 15)
    return {"ok": True, "submitted": True, "folder": str(path), "since": since, "window_verified": ok, "windows": titles}


def project_changes(folder: str, since: float) -> dict:
    try:
        path = check_folder(folder)
    except ValueError as exc:
        return {"ok": False, "code": "bad_folder", "error": str(exc)}
    files = changes_since(path, float(since))
    return {"ok": True, "folder": str(path), "changed_files": files, "running": bool(window_titles("Antigravity IDE"))}


def claude_code_run(folder: str, prompt: str, run_id: str, resume: Optional[str], on_progress: Callable[[str], None],
                    mcp_command: list, timeout: int = 30 * 60) -> dict:
    """Runs Claude Code headless in the project. Each tool it uses is reported as progress; any permission it
    needs goes to the MCP tool `mcp__neurodesk__approve` (relayed to the user); the final result, session id (to
    continue later), cost and changed files are returned. Emergency Stop ends it."""
    try:
        path = check_folder(folder)
    except ValueError as exc:
        return {"ok": False, "code": "bad_folder", "error": str(exc)}
    cli = _claude_code_cli()
    if not cli:
        return {"ok": False, "code": "not_installed",
                "error": "Claude Code (the `claude` command) is not installed on this PC. Install it from https://claude.com/claude-code and sign in once."}
    mcp = {"mcpServers": {"neurodesk": {"command": mcp_command[0], "args": mcp_command[1:], "env": {"NEURODESK_RUN_ID": run_id}}}}
    args = [cli, "-p", prompt, "--output-format", "stream-json", "--verbose", "--mcp-config", json.dumps(mcp),
            "--permission-prompt-tool", "mcp__neurodesk__approve", "--max-turns", "60"]
    if resume:
        args += ["-r", resume]
    since = time.time()
    proc = subprocess.Popen(args, cwd=str(path), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace")
    stop_control.register(proc)
    final, session_id = None, resume
    started = time.time()
    try:
        for line in proc.stdout:
            if time.time() - started > timeout:
                proc.kill()
                return {"ok": False, "code": "timeout", "error": "Claude Code did not finish within 30 minutes; it was stopped.", "session_id": session_id}
            try:
                event = json.loads(line)
            except ValueError:
                continue
            session_id = event.get("session_id") or session_id
            if event.get("type") == "assistant":
                for block in (event.get("message") or {}).get("content") or []:
                    if block.get("type") == "tool_use":
                        target = (block.get("input") or {}).get("file_path") or (block.get("input") or {}).get("command") or ""
                        on_progress(f"Claude Code: {block.get('name')} {str(target)[:120]}".strip())
            elif event.get("type") == "result":
                final = event
        proc.wait(timeout=30)
    finally:
        stop_control.unregister(proc)
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Stopped by Emergency Stop.", "session_id": session_id}
    if final is None:
        err = (proc.stderr.read() if proc.stderr else "")[:400]
        return {"ok": False, "code": "error", "error": err or "Claude Code ended without a result.", "session_id": session_id}
    return {"ok": not final.get("is_error"), "result": str(final.get("result") or "")[:6000], "session_id": final.get("session_id") or session_id,
            "cost_usd": final.get("total_cost_usd"), "turns": final.get("num_turns"),
            "denied": [d.get("tool_name") for d in final.get("permission_denials") or [] if isinstance(d, dict)],
            "changed_files": changes_since(path, since), "folder": str(path),
            "error": str(final.get("result") or "")[:400] if final.get("is_error") else None}
