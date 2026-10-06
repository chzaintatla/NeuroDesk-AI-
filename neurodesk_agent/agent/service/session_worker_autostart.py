"""
Gets the Session Worker running inside a logged-in user's desktop session.

A Windows Service runs as LocalSystem in Session 0, which has no desktop —
it cannot simply spawn a normal child process and expect it to show up where
a user can interact with it (PyAutoGUI would fail silently or throw). There
are two ways to bridge that gap; this module uses both, in order of when
they're useful:

1. `ensure_logon_task_registered()` — registers a per-user Scheduled Task
   with an ONLOGON trigger via `schtasks`. This is Microsoft's documented,
   supported way to run something in a user's session from a service, and it
   self-heals across logout/login and reboots without the service having to
   do anything further. This is the primary mechanism.

2. `try_launch_in_active_session()` — a best-effort immediate launch via
   WTSQueryUserToken + CreateProcessAsUser, for the case where a user is
   already logged in when the service starts (so we don't wait for their
   next logon). This uses low-level pywin32 APIs that are finicky and not
   available/needed on non-Windows dev machines, so every failure here is
   swallowed — the scheduled task above is the reliable fallback.
"""
import subprocess
import sys
from pathlib import Path

_TASK_NAME = "NeuroDeskSessionWorker"


def _session_worker_dir() -> Path:
    return Path(__file__).resolve().parent.parent.parent  # neurodesk_agent/


def _python_exe() -> str:
    return sys.executable


def ensure_logon_task_registered() -> bool:
    """Idempotent: safe to call every time the service starts."""
    script = _session_worker_dir() / "run_session_worker.py"
    if not script.exists():
        return False

    command = f'"{_python_exe()}" "{script}"'
    try:
        result = subprocess.run(
            [
                "schtasks", "/Create", "/TN", _TASK_NAME,
                "/TR", command,
                "/SC", "ONLOGON",
                "/RL", "LIMITED",
                "/F",  # overwrite if it already exists — keeps this idempotent
            ],
            capture_output=True, text=True, timeout=15,
        )
        return result.returncode == 0
    except Exception:
        return False


def unregister_logon_task() -> bool:
    try:
        result = subprocess.run(
            ["schtasks", "/Delete", "/TN", _TASK_NAME, "/F"],
            capture_output=True, text=True, timeout=15,
        )
        return result.returncode == 0
    except Exception:
        return False


def try_launch_in_active_session() -> bool:
    """Best-effort: if a user is already logged into the console session,
    launch the Session Worker into it right away instead of waiting for
    their next logon. Every failure mode here (no pywin32, no active
    session, insufficient privilege) is expected and non-fatal."""
    try:
        import win32ts
        import win32process
        import win32security
        import win32con
    except ImportError:
        return False  # pywin32 not installed — schtasks fallback still applies

    try:
        session_id = win32ts.WTSGetActiveConsoleSessionId()
        if session_id in (0xFFFFFFFF, -1):
            return False  # no one logged into the console right now

        user_token = win32ts.WTSQueryUserToken(session_id)
        try:
            env = win32process.CreateEnvironmentBlock(user_token, False)
            startup_info = win32process.STARTUPINFO()

            script = _session_worker_dir() / "run_session_worker.py"
            command_line = f'"{_python_exe()}" "{script}"'

            win32process.CreateProcessAsUser(
                user_token,
                None,
                command_line,
                None, None, False,
                win32con.CREATE_NEW_CONSOLE | win32con.CREATE_UNICODE_ENVIRONMENT,
                env,
                str(_session_worker_dir()),
                startup_info,
            )
            return True
        finally:
            user_token.Close()
    except Exception:
        return False
