"""
Entry point for the installed agent (NeuroDeskAgent.exe, built by PyInstaller).

Runs the Agent API (8002) and the Session Worker (8003) together in ONE
process inside the logged-in user's session. The installer starts it at every
Windows logon (HKLM Run key), and the desktop app starts it on demand if it
isn't already up.

Why not the Windows Service (agent/service/windows_service.py)? A service runs
as SYSTEM in Session 0: `Start-Process chrome` would open an invisible window
and `~/Desktop` would be SYSTEM's desktop, so most tools would silently do the
wrong thing. Running in the user's own session makes every tool behave exactly
as it does in development (`python run_agent.py`).
"""
import os
import socket
import sys
import threading
from pathlib import Path

AGENT_PORT = 8002
SESSION_WORKER_PORT = 8003
HOST = "127.0.0.1"  # only the local desktop app talks to the agent; also avoids a firewall prompt


def data_dir() -> Path:
    """Writable per-user folder (the install folder under Program Files is read-only)."""
    base = os.environ.get("LOCALAPPDATA") or str(Path.home())
    path = Path(base) / "NeuroDesk"
    path.mkdir(parents=True, exist_ok=True)
    return path


def _port_in_use(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.5)
        return s.connect_ex((HOST, port)) == 0


def _redirect_output_if_windowless():
    """A --noconsole build has no stdout/stderr; uvicorn's logging would crash
    writing to None. Send everything to a log file instead."""
    if sys.stdout is None or sys.stderr is None:
        log_dir = data_dir() / "logs"
        log_dir.mkdir(exist_ok=True)
        log = open(log_dir / "agent.log", "a", buffering=1, encoding="utf-8")
        sys.stdout = log
        sys.stderr = log


def _serve(app, port: int):
    import uvicorn
    config = uvicorn.Config(app, host=HOST, port=port, log_level="info", log_config=None)
    uvicorn.Server(config).run()


def main():
    # The Windows startup entry passes --autostart. The desktop app's "Start with Windows"
    # switch creates this flag file to opt out without needing admin rights.
    if "--autostart" in sys.argv and (data_dir() / "autostart.off").exists():
        return

    _redirect_output_if_windowless()
    import logging
    logging.basicConfig(level=logging.INFO, stream=sys.stdout,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")

    # Single instance: the logon autostart and the desktop app may both try to start us.
    if _port_in_use(AGENT_PORT):
        print(f"NeuroDesk Agent already running on port {AGENT_PORT}; exiting.")
        return

    from agent.main import app as agent_app
    from agent.session.session_worker import app as session_app

    threads = [threading.Thread(target=_serve, args=(agent_app, AGENT_PORT), daemon=True)]
    if not _port_in_use(SESSION_WORKER_PORT):
        threads.append(threading.Thread(target=_serve, args=(session_app, SESSION_WORKER_PORT), daemon=True))

    for t in threads:
        t.start()
    print(f"NeuroDesk Agent running on http://{HOST}:{AGENT_PORT} (session worker :{SESSION_WORKER_PORT})")
    for t in threads:
        t.join()


if __name__ == "__main__":
    main()
