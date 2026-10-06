"""
Install, start, stop, remove, or debug the NeuroDesk Agent Windows Service.

Must be run from an elevated (Administrator) command prompt:

    python run_service.py install
    python run_service.py start
    python run_service.py stop
    python run_service.py remove
    python run_service.py debug     # runs in the foreground, no install needed

This is the production path (background service that starts with Windows).
For local development, `python run_agent.py` still works and is simpler —
it's the exact same FastAPI app (agent.main:app), just run as a normal
foreground process instead of a Windows Service.
"""
import win32serviceutil

from agent.service.windows_service import NeuroDeskAgentService

if __name__ == "__main__":
    win32serviceutil.HandleCommandLine(NeuroDeskAgentService)
