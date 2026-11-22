"""Terminals on this PC: discovery, independent shell sessions, commands with live output, cancellation, and
one-off administrator commands through Windows' own UAC prompt.

TerminalDiscoveryService
    Windows PowerShell, PowerShell 7 (pwsh) and Command Prompt, each only when its executable is really there, with
    its version read from the shell itself. VS Code's integrated terminals are not observable from outside VS Code, so
    they are reported as not supported (never claimed).

TerminalSessionManager
    Every session is its own long-lived shell process with its own pipes: its own working directory and variables.
    A command is written to that shell's stdin, followed by a marker line that reports the exit code and the
    directory, so the output of one command is never mixed with another session's. stdout and stderr are read
    separately. Commands are run one at a time per session (a second one is refused while one runs).

    Cancel stops the processes the command started (the session's child processes); if the shell itself is busy,
    the whole session is stopped and reported as closed.

ElevationManager
    An administrator command is run with Start-Process -Verb RunAs, which makes Windows show its UAC prompt on the
    PC. Nothing is bypassed: if the prompt is declined, the command does not run and that is reported. The elevated
    process writes its output, exit code and whether it really had administrator rights to a file only it and the
    user can read, and the agent reads it back. Each administrator command needs its own UAC approval; there is no
    standing elevated session.
"""
import base64
import ctypes
import json
import os
import re
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
from datetime import datetime
from pathlib import Path
from typing import Optional

try:
    import psutil
except ImportError:
    psutil = None

_SYS = Path(os.environ.get("SystemRoot") or r"C:\Windows") / "System32"
MAX_OUTPUT = 2_000_000          # characters kept per command
MAX_SESSIONS = 8
DEFAULT_TIMEOUT = 600
_PROMPTS = re.compile(r"(\?\s*$|:\s*$|\[y/n\]|\(y/n\)|\[Y\]\s*Yes|press any key|password|continue\?)", re.I)


class TerminalError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code, self.message = code, message


def is_elevated() -> bool:
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except (AttributeError, OSError):
        return False


# ---------------------------------------------------------------- discovery

def _version(args: list) -> Optional[str]:
    try:
        out = subprocess.run(args, capture_output=True, text=True, timeout=20, encoding="utf-8", errors="replace",
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        return (out.stdout or "").strip().splitlines()[0].strip() if out.stdout.strip() else None
    except (OSError, subprocess.TimeoutExpired, IndexError):
        return None


def _pwsh_path() -> Optional[str]:
    found = shutil.which("pwsh")
    if found:
        return found
    for base in (os.environ.get("ProgramFiles"), os.environ.get("ProgramW6432")):
        if base:
            p = Path(base) / "PowerShell" / "7" / "pwsh.exe"
            if p.exists():
                return str(p)
    return None


SHELLS = {
    "powershell": {"name": "Windows PowerShell", "exe": lambda: str(_SYS / "WindowsPowerShell" / "v1.0" / "powershell.exe")},
    "pwsh": {"name": "PowerShell 7", "exe": _pwsh_path},
    "cmd": {"name": "Command Prompt", "exe": lambda: str(_SYS / "cmd.exe")},
}


def discover() -> dict:
    out = []
    for key, s in SHELLS.items():
        exe = s["exe"]()
        if not exe or not Path(exe).exists():
            out.append({"type": key, "name": s["name"], "installed": False})
            continue
        if key == "cmd":
            ver = _version([exe, "/c", "ver"])
        else:
            ver = _version([exe, "-NoLogo", "-NoProfile", "-Command", "$PSVersionTable.PSVersion.ToString()"])
        out.append({"type": key, "name": s["name"], "installed": True, "exe": exe, "version": ver})
    out.append({"type": "vscode", "name": "VS Code integrated terminal", "installed": None, "supported": False,
                "limitation": "VS Code's own terminals cannot be observed or controlled from outside VS Code; NeuroDesk runs commands in its own sessions instead."})
    return {"ok": True, "terminals": out, "agent_elevated": is_elevated()}


# ---------------------------------------------------------------- sessions

class Command:
    def __init__(self, cid: str, text: str, timeout: int):
        self.id, self.text, self.timeout = cid, text, timeout
        self.started = time.time()
        self.ended: Optional[float] = None
        self.stdout: list = []       # (seq, text)
        self.stderr: list = []
        self.size = 0
        self.truncated = False
        self.exit_code: Optional[int] = None
        self.state = "running"       # running | completed | failed | timed_out | cancelled | waiting_for_input
        self.cancel_requested = False
        self.done = threading.Event()
        self.last_output = time.time()


class Session:
    def __init__(self, kind: str, cwd: Optional[str]):
        exe = SHELLS[kind]["exe"]()
        if not exe or not Path(exe).exists():
            raise TerminalError("not_installed", f"{SHELLS[kind]['name']} is not installed on this PC.")
        if cwd and not Path(cwd).is_dir():
            raise TerminalError("not_found", f"The folder {cwd} does not exist.")
        self.id = uuid.uuid4().hex[:8]
        self.kind, self.exe = kind, exe
        self.created = time.time()
        self.last_activity = self.created
        self.cwd = cwd or str(Path.home())
        self.seq = 0
        self.lock = threading.Lock()
        self.current: Optional[Command] = None
        self.history: list = []
        args = [exe, "/Q", "/K"] if kind == "cmd" else [exe, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "-"]
        env = dict(os.environ, PYTHONIOENCODING="utf-8")
        self.proc = subprocess.Popen(args, cwd=self.cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0) | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0),
                                     env=env)
        self.closed = False
        self.partial = {"out": "", "err": ""}
        self.partial_at = {"out": 0.0, "err": 0.0}
        threading.Thread(target=self._read, args=(self.proc.stdout, "out"), daemon=True).start()
        threading.Thread(target=self._read, args=(self.proc.stderr, "err"), daemon=True).start()
        if kind == "powershell" or kind == "pwsh":
            self._write("$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8\n")
        else:
            self._write("@echo off\nchcp 65001 >nul\n")
        # an empty first command swallows the shell's banner and first prompt, so they never show in real output
        warm = self.run("ver >nul" if kind == "cmd" else "$null", 30, internal=True)
        if not warm.done.wait(20):
            self.close()
            raise TerminalError("start_failed", f"{SHELLS[kind]['name']} did not start properly.")
        self.history.clear()

    # -- io
    def _write(self, text: str):
        self.proc.stdin.write(text.encode("utf-8"))
        self.proc.stdin.flush()

    def _chunks(self, stream, which: str):
        """Whole lines as they come; a line without its newline yet (a prompt like "Continue? ") is kept in
        self.partial so a waiting prompt can be seen."""
        buf = b""
        while True:
            data = stream.read1(4096) if hasattr(stream, "read1") else stream.readline()
            if not data:
                break
            buf += data
            if self.current is not None:
                self.current.last_output = time.time()
            *lines, buf = buf.split(b"\n")
            self.partial[which] = buf.decode("utf-8", errors="replace").rstrip("\r")
            if lines:
                self.partial_at[which] = time.time()
            for ln in lines:
                yield ln
        if buf:
            yield buf

    def _read(self, stream, which: str):
        for raw in self._chunks(stream, which):
            line = raw.decode("utf-8", errors="replace").rstrip("\r\n")
            cmd = self.current
            if cmd is None:
                continue
            if which == "out":
                m = re.search(r"@@ND_DONE_" + re.escape(cmd.id) + r" (-?\d+|) ?(.*?)@@", line)
                if m:
                    before = line[:m.start()]
                    if before.strip():
                        self._add(cmd, "out", before)
                    code = m.group(1)
                    cmd.exit_code = int(code) if code not in ("", None) else None
                    if m.group(2).strip():
                        self.cwd = m.group(2).strip()
                    time.sleep(0.15)  # let stderr catch up
                    cmd.ended = time.time()
                    if cmd.state in ("running", "waiting_for_input"):
                        cmd.state = "completed" if (cmd.exit_code in (0, None)) else "failed"
                    cmd.done.set()
                    continue
            if re.fullmatch(r">?\s*", line) and self.kind == "cmd":
                continue  # cmd's own prompt
            self._add(cmd, which, line)
        if not self.closed:
            self.closed = True
            cmd = self.current
            if cmd is not None and not cmd.done.is_set():
                cmd.ended = time.time()
                cmd.state = "cancelled" if cmd.cancel_requested else "failed"
                cmd.done.set()

    def _add(self, cmd: Command, which: str, line: str):
        self.seq += 1
        cmd.last_output = time.time()
        if cmd.state == "waiting_for_input":
            cmd.state = "running"
        if cmd.size > MAX_OUTPUT:
            cmd.truncated = True
            return
        cmd.size += len(line) + 1
        (cmd.stdout if which == "out" else cmd.stderr).append((self.seq, line))

    # -- commands
    def run(self, text: str, timeout: int, internal: bool = False) -> Command:
        if self.closed:
            raise TerminalError("session_closed", "This terminal session has been closed.")
        with self.lock:
            if self.current is not None and not self.current.done.is_set():
                raise TerminalError("busy", "A command is still running in this session. Wait for it, stop it, or use another session.")
            cmd = Command(uuid.uuid4().hex[:10], text, timeout)
            self.current = cmd
            if not internal:
                self.history.append(cmd)
                self.history = self.history[-50:]
            self.last_activity = time.time()
            mark = f"@@ND_DONE_{cmd.id}"
            if self.kind == "cmd":
                # one line per command; ERRORLEVEL / CD on the next line are read after it ran
                # The marker goes on the same line as the (last) command, so a program reading input (set /p, pause,
                # an installer asking y/n) reads the user's answer, never the marker. "call" with %^VAR% expands
                # ERRORLEVEL / CD after the command ran.
                lines = [ln for ln in text.replace("\r", "").split("\n") if ln.strip()]
                for ln in lines[:-1]:
                    self._write(ln + "\n")
                self._write(f"{lines[-1]} & call echo @@ND_DONE_{cmd.id} %^ERRORLEVEL% %^CD%@@\n")
            else:
                b64 = base64.b64encode(text.encode("utf-8")).decode()
                # dot-sourced, so "cd" and variables stay in this session; errors are written to stderr as text
                # errors (PowerShell's and a program's stderr) are written to stderr as their plain message
                self._write(
                    "$global:LASTEXITCODE=0; $__ok=$true; try { . ([ScriptBlock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('"
                    + b64 + "')))) 2>&1 | ForEach-Object { if ($_ -is [Management.Automation.ErrorRecord]) { [Console]::Error.WriteLine($_.ToString()) } "
                    + "else { $_ } } | Out-String -Stream -Width 4096 } catch { $__ok=$false; [Console]::Error.WriteLine($_.ToString()) }; "
                    + "$__c = if (-not $__ok) { 1 } elseif ($LASTEXITCODE) { $LASTEXITCODE } else { 0 }; "
                    + f"[Console]::Out.WriteLine('{mark} ' + $__c + ' ' + (Get-Location).ProviderPath + '@@')\n")
        threading.Thread(target=self._watch, args=(cmd,), daemon=True).start()
        return cmd

    def _watch(self, cmd: Command):
        while not cmd.done.wait(0.5):
            now = time.time()
            if now - cmd.started > cmd.timeout:
                cmd.state = "timed_out"
                self._stop_children()
                cmd.done.wait(5)
                if not cmd.done.is_set():
                    cmd.ended = time.time()
                    cmd.done.set()
                    self.close()
                return
            last = self.partial["out"] or self.partial["err"] or (
                (cmd.stdout[-1][1] if cmd.stdout else "") if not cmd.stderr or (cmd.stdout and cmd.stdout[-1][0] > cmd.stderr[-1][0]) else cmd.stderr[-1][1])
            if now - cmd.last_output > 3 and last and _PROMPTS.search(last) and cmd.state == "running":
                cmd.state = "waiting_for_input"

    def send_input(self, text: str):
        cmd = self.current
        if cmd is None or cmd.done.is_set():
            raise TerminalError("not_running", "No command is running in this session.")
        self._write(text + "\n")
        cmd.state = "running"
        cmd.last_output = time.time()

    def _stop_children(self) -> list:
        stopped = []
        if psutil is None:
            return stopped
        try:
            kids = psutil.Process(self.proc.pid).children(recursive=True)
        except psutil.Error:
            return stopped
        for k in kids:
            try:
                if k.name().lower() == "conhost.exe":
                    continue  # the shell's own console: killing it would end the session
                stopped.append({"pid": k.pid, "name": k.name()})
                k.kill()
            except psutil.Error:
                pass
        return stopped

    def cancel(self) -> dict:
        cmd = self.current
        if cmd is None or cmd.done.is_set():
            return {"ok": False, "code": "not_running", "error": "No command is running in this session."}
        cmd.cancel_requested = True
        stopped = self._stop_children()
        if cmd.done.wait(4):
            cmd.state = "cancelled"
            return {"ok": True, "confirmed": True, "stopped": stopped, "session_closed": False}
        # the shell itself is busy (a built-in command): stop the session
        self.close()
        cmd.done.wait(3)
        cmd.state, cmd.ended = "cancelled", cmd.ended or time.time()
        cmd.done.set()
        return {"ok": True, "confirmed": not self.alive(), "stopped": stopped, "session_closed": True}

    def alive(self) -> bool:
        return self.proc.poll() is None

    def close(self):
        if self.alive():
            try:
                if psutil is not None:
                    for k in psutil.Process(self.proc.pid).children(recursive=True):
                        try:
                            k.kill()
                        except psutil.Error:
                            pass
                self.proc.kill()
            except (psutil.Error if psutil else OSError, OSError):
                pass
        self.closed = True

    def info(self) -> dict:
        cmd = self.current
        return {"session_id": self.id, "type": self.kind, "name": SHELLS[self.kind]["name"], "pid": self.proc.pid, "cwd": self.cwd,
                "elevated": False, "privilege": "standard", "alive": self.alive() and not self.closed,
                "created_at": _iso(self.created), "last_activity": _iso(self.last_activity),
                "busy": bool(cmd and not cmd.done.is_set()), "active_command": (cmd.text[:200] if cmd and not cmd.done.is_set() else None),
                "commands": len(self.history)}


def _iso(t: Optional[float]) -> Optional[str]:
    return datetime.utcfromtimestamp(t).isoformat() + "Z" if t else None


_SESSIONS: dict = {}
_GLOCK = threading.Lock()


def create_session(kind: str, cwd: Optional[str] = None) -> dict:
    if kind not in SHELLS:
        raise TerminalError("bad_args", "Terminal type must be powershell, pwsh or cmd.")
    with _GLOCK:
        for sid in [k for k, s in _SESSIONS.items() if not s.alive() or s.closed]:
            _SESSIONS.pop(sid, None)
        if len(_SESSIONS) >= MAX_SESSIONS:
            raise TerminalError("too_many", f"{MAX_SESSIONS} terminal sessions are open; close one first.")
        s = Session(kind, cwd)
        _SESSIONS[s.id] = s
    return {"ok": True, **s.info()}


def _session(sid: str) -> Session:
    s = _SESSIONS.get(str(sid or ""))
    if s is None or s.closed or not s.alive():
        raise TerminalError("no_session", "That terminal session is not open (it may have been closed or NeuroDesk restarted).")
    return s


def list_sessions() -> dict:
    return {"ok": True, "sessions": [s.info() for s in _SESSIONS.values() if s.alive() and not s.closed]}


def result_of(s: Session, cmd: Command, since: int = 0) -> dict:
    out = [t for q, t in cmd.stdout if q > since]
    if cmd.state == "waiting_for_input" and s.partial["out"]:
        out.append(s.partial["out"])
    err = [t for q, t in cmd.stderr if q > since]
    last = max([q for q, _ in cmd.stdout[-1:]] + [q for q, _ in cmd.stderr[-1:]] + [since])
    return {"ok": True, "session_id": s.id, "terminal": s.kind, "command_id": cmd.id, "command": cmd.text[:500], "state": cmd.state,
            "exit_code": cmd.exit_code, "stdout": "\n".join(out), "stderr": "\n".join(err), "seq": last, "cwd": s.cwd,
            "started_at": _iso(cmd.started), "ended_at": _iso(cmd.ended),
            "duration_s": round((cmd.ended or time.time()) - cmd.started, 2), "timed_out": cmd.state == "timed_out",
            "cancelled": cmd.state == "cancelled", "truncated": cmd.truncated, "privilege": "standard"}


def execute(sid: str, text: str, timeout: int = DEFAULT_TIMEOUT, wait: float = 0, on_output=None) -> dict:
    """Runs text in that session. With wait>0, waits up to that many seconds (calling on_output with new lines)."""
    if not text or not text.strip():
        raise TerminalError("bad_args", "No command given.")
    s = _session(sid)
    cmd = s.run(text, max(5, min(int(timeout or DEFAULT_TIMEOUT), 3600)))
    seen = 0
    end = time.time() + max(0.0, float(wait))
    while time.time() < end and not cmd.done.wait(1.0):
        if on_output:
            r = result_of(s, cmd, seen)
            if r["stdout"] or r["stderr"]:
                on_output(r)
                seen = r["seq"]
        if cmd.state == "waiting_for_input":
            break
    return result_of(s, cmd)


def output(sid: str, since: int = 0) -> dict:
    s = _session(sid)
    if not s.history:
        raise TerminalError("no_command", "No command has run in this session yet.")
    return result_of(s, s.history[-1], since)


def cancel(sid: str) -> dict:
    return _session(sid).cancel()


def cancel_all() -> int:
    """Stops whatever is running in every session (the remote desktop's "Stop AI"). The sessions stay open."""
    stopped = 0
    for s in list(_SESSIONS.values()):
        if s.current is not None and not s.current.done.is_set():
            s.cancel()
            stopped += 1
    return stopped


def close_session(sid: str) -> dict:
    s = _SESSIONS.get(str(sid or ""))
    if s is None:
        raise TerminalError("no_session", "That terminal session is not open.")
    s.close()
    _SESSIONS.pop(s.id, None)
    time.sleep(0.3)
    return {"ok": True, "closed": s.id, "confirmed": not s.alive(), "others": [x.id for x in _SESSIONS.values()]}


def send_input(sid: str, text: str) -> dict:
    _session(sid).send_input(text)
    return {"ok": True}


# ---------------------------------------------------------------- one command, no session

def run_once(kind: str, text: str, cwd: Optional[str] = None, timeout: int = 120, on_output=None) -> dict:
    """A fresh session for one command, closed afterwards (version checks, diagnostics, installs)."""
    info = create_session(kind, cwd)
    try:
        return execute(info["session_id"], text, timeout, wait=timeout + 5, on_output=on_output)
    finally:
        s = _SESSIONS.get(info["session_id"])
        if s is not None and (s.current is None or s.current.done.is_set()):
            close_session(info["session_id"])


# ---------------------------------------------------------------- administrator (UAC)

def run_elevated(kind: str, text: str, cwd: Optional[str] = None, timeout: int = 600) -> dict:
    """One command as administrator. Windows shows its UAC prompt on the PC; nothing runs unless it is approved
    there. The result says whether the process really had administrator rights."""
    if kind not in ("powershell", "pwsh", "cmd"):
        raise TerminalError("bad_args", "Unknown terminal type.")
    shell = SHELLS["pwsh" if kind == "pwsh" and _pwsh_path() else "powershell"]["exe"]()
    work = Path(tempfile.mkdtemp(prefix="nd-admin-"))
    outf, errf, resf = work / "out.txt", work / "err.txt", work / "result.json"
    if kind == "cmd":
        inner = f"& $env:ComSpec /d /c {_ps_quote(text)} 1> {_ps_quote(str(outf))} 2> {_ps_quote(str(errf))}; $c = $LASTEXITCODE"
    else:
        b64 = base64.b64encode(text.encode("utf-8")).decode()
        inner = ("$c = 0; try { & ([ScriptBlock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + b64 + "')))) "
                 f"1> {_ps_quote(str(outf))} 2> {_ps_quote(str(errf))}; if ($LASTEXITCODE) {{ $c = $LASTEXITCODE }} }} "
                 f"catch {{ $c = 1; $_.ToString() | Out-File -Append {_ps_quote(str(errf))} }}")
    script = ("$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator); "
              + (f"Set-Location -LiteralPath {_ps_quote(cwd)}; " if cwd else "")
              + inner + "; "
              + f"@{{ admin = $admin; exit_code = $c }} | ConvertTo-Json | Out-File -Encoding utf8 {_ps_quote(str(resf))}")
    enc = base64.b64encode(script.encode("utf-16-le")).decode()
    started = time.time()
    launcher = (f"try {{ $p = Start-Process -FilePath {_ps_quote(shell)} -Verb RunAs -WindowStyle Hidden -PassThru "
                f"-ArgumentList '-NoProfile','-NonInteractive','-EncodedCommand','{enc}'; $p.WaitForExit({int(timeout) * 1000}) | Out-Null; "
                "if (-not $p.HasExited) { 'TIMEOUT' } else { 'DONE' } } catch { 'DENIED: ' + $_.Exception.Message }")
    try:
        r = subprocess.run([SHELLS["powershell"]["exe"](), "-NoProfile", "-NonInteractive", "-Command", launcher], capture_output=True, text=True,
                           timeout=timeout + 60, encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        state = (r.stdout or "").strip()
    except subprocess.TimeoutExpired:
        state = "TIMEOUT"
    base = {"terminal": kind, "command": text[:500], "started_at": _iso(started), "ended_at": _iso(time.time()),
            "duration_s": round(time.time() - started, 2), "privilege": "administrator"}
    try:
        if state.startswith("DENIED"):
            return {"ok": False, "code": "elevation_denied", "error": "The Windows administrator prompt (UAC) was declined or cancelled, so the command was NOT run.",
                    "detail": state[7:].strip()[:300], **base}
        if state == "TIMEOUT":
            return {"ok": False, "code": "timeout", "error": f"The administrator command did not finish within {timeout} s (it may still be running).", **base}
        try:
            res = json.loads(resf.read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {"ok": False, "code": "unknown", "error": "The administrator command's result could not be read; whether it ran is unknown.", **base}
        out = outf.read_text(encoding="utf-8", errors="replace") if outf.exists() else ""
        err = errf.read_text(encoding="utf-8", errors="replace") if errf.exists() else ""
        code = int(res.get("exit_code") or 0)
        return {"ok": True, "elevated_verified": bool(res.get("admin")), "exit_code": code, "state": "completed" if code == 0 else "failed",
                "stdout": out[:MAX_OUTPUT].strip(), "stderr": err[:MAX_OUTPUT].strip(), **base}
    finally:
        shutil.rmtree(work, ignore_errors=True)


def _ps_quote(s: str) -> str:
    return "'" + str(s).replace("'", "''") + "'"
