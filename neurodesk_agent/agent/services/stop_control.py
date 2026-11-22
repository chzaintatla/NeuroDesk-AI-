"""
Emergency Stop, agent side. Two things happen when someone hits the button:
1. New work stops being accepted — execute()/execute_plan() check
   is_stopped() before doing anything.
2. Whatever's already running gets killed — PowerShell/cmd processes started
   via system_tool.execute_command are tracked in _active_processes so
   request_stop() can actually terminate them, not just refuse new work.

A blocking subprocess.run() call can't be interrupted from outside once
started; that's why execute_command uses Popen + a manual wait loop instead
(see system_tool.py), so a running command notices the stop flag within a
fraction of a second instead of running to completion regardless.
"""
import threading

_lock = threading.Lock()
_stopped = False
_active_processes: set = set()


def is_stopped() -> bool:
    with _lock:
        return _stopped


def request_stop():
    global _stopped
    with _lock:
        _stopped = True
        procs = list(_active_processes)
    for proc in procs:
        try:
            proc.terminate()
        except Exception:
            pass


def terminate_running():
    """Ends what is running without latching Emergency Stop (the remote desktop's "Stop AI")."""
    with _lock:
        procs = list(_active_processes)
    for proc in procs:
        try:
            proc.terminate()
        except Exception:
            pass


def resume():
    global _stopped
    with _lock:
        _stopped = False


def register(proc):
    with _lock:
        _active_processes.add(proc)


def unregister(proc):
    with _lock:
        _active_processes.discard(proc)
