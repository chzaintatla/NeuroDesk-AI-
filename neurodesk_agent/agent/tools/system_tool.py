import shutil
import subprocess
import threading
import time
import psutil
import platform
import socket

from agent.services import stop_control


def get_system_info() -> dict:
    mem = psutil.virtual_memory()
    disk = psutil.disk_usage("/")
    return {
        "os": platform.system(),
        "os_version": platform.version(),
        "architecture": platform.machine(),
        "hostname": socket.gethostname(),
        "cpu_count": psutil.cpu_count(),
        "cpu_percent": psutil.cpu_percent(interval=0.5),
        "memory": {
            "total_gb": round(mem.total / (1024 ** 3), 2),
            "used_gb": round(mem.used / (1024 ** 3), 2),
            "percent": mem.percent,
        },
        "disk": {
            "total_gb": round(disk.total / (1024 ** 3), 2),
            "used_gb": round(disk.used / (1024 ** 3), 2),
            "percent": disk.percent,
        },
    }


def detect_terminals() -> list:
    """Which shells are actually available on this machine — the plan calls
    this out explicitly (system.terminals) so the Terminal Tool knows what it
    can offer before trying to run anything."""
    candidates = {"cmd": "cmd.exe", "powershell": "powershell.exe", "pwsh": "pwsh.exe"}
    return [name for name, exe in candidates.items() if shutil.which(exe)]


def run_discovery() -> dict:
    """Full system-discovery snapshot: OS/hardware info, available terminals,
    and installed applications. This is what gets pushed up to the backend's
    system_inventory table (see neurodesk-backend app/api/devices.py
    PUT /devices/{id}/inventory) — not sent unprompted to mobile, per the
    plan's "don't send everything automatically" guidance; it's stored so the
    AI Brain can answer "what's my OS/RAM/installed apps" on request."""
    from agent.tools import application_tool

    info = get_system_info()
    try:
        apps = application_tool.list_installed().get("apps", [])
    except Exception:
        apps = []

    return {
        "os_name": info["os"],
        "os_version": info["os_version"],
        "architecture": info["architecture"],
        "hostname": info["hostname"],
        "cpu_count": info["cpu_count"],
        "memory_total_gb": info["memory"]["total_gb"],
        "disk_total_gb": info["disk"]["total_gb"],
        "terminals": detect_terminals(),
        "installed_applications": apps,
    }


def _drain(pipe, sink: list):
    """Continuously reads a pipe into `sink` on its own thread. Without this,
    a command that writes more than the OS pipe buffer (~64KB on Windows)
    before exiting deadlocks: the child blocks on a full pipe, poll() never
    returns, and the process never reaches the communicate() call that would
    have read it — so the timeout never even fires. Draining as it's
    produced avoids that entirely."""
    try:
        for line in iter(pipe.readline, ""):
            sink.append(line)
    except Exception:
        pass
    finally:
        try:
            pipe.close()
        except Exception:
            pass


def execute_command(cmd: str, shell: str = "powershell", timeout: int = 60) -> dict:
    """Runs via Popen + a polling wait (instead of subprocess.run) so Emergency
    Stop can actually kill this process mid-flight — see
    agent/services/stop_control.py. A blocking subprocess.run() call ignores
    everything happening outside it until it finishes on its own; this
    doesn't."""
    if stop_control.is_stopped():
        return {"error": "Emergency stop is active", "status": "cancelled", "exit_code": -1}

    extra = {}
    if shell == "powershell" and "\n" in cmd:
        # a multi-line script (here-strings, C# blocks, quotes) cannot survive being passed as one command-line argument:
        # send it encoded, and read the answer as UTF-8 so a network or device name with an accent or emoji stays intact
        import base64
        script = "[Console]::OutputEncoding = [Text.Encoding]::UTF8; $OutputEncoding = [Text.Encoding]::UTF8\n" + cmd
        args = ["powershell", "-NonInteractive", "-EncodedCommand", base64.b64encode(script.encode("utf-16-le")).decode("ascii")]
        extra = {"encoding": "utf-8", "errors": "replace"}
    else:
        args = ["powershell", "-NonInteractive", "-Command", cmd] if shell == "powershell" else cmd
    proc = subprocess.Popen(
        args, shell=(shell != "powershell"),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, **extra,
    )
    stop_control.register(proc)

    stdout_lines: list = []
    stderr_lines: list = []
    stdout_thread = threading.Thread(target=_drain, args=(proc.stdout, stdout_lines), daemon=True)
    stderr_thread = threading.Thread(target=_drain, args=(proc.stderr, stderr_lines), daemon=True)
    stdout_thread.start()
    stderr_thread.start()

    def _join_readers():
        stdout_thread.join(timeout=5)
        stderr_thread.join(timeout=5)

    try:
        waited = 0.0
        poll_interval = 0.2
        while proc.poll() is None:
            if stop_control.is_stopped():
                proc.terminate()
                _join_readers()
                return {"error": "Cancelled by emergency stop", "status": "cancelled", "exit_code": -1}
            if waited >= timeout:
                proc.terminate()
                _join_readers()
                return {"error": "Command timed out", "status": "error", "exit_code": -1}
            time.sleep(poll_interval)
            waited += poll_interval

        _join_readers()
        return {
            "stdout": "".join(stdout_lines).strip(),
            "stderr": "".join(stderr_lines).strip(),
            "exit_code": proc.returncode,
            "status": "success" if proc.returncode == 0 else "error",
        }
    except Exception as e:
        return {"error": str(e), "status": "error", "exit_code": -1}
    finally:
        stop_control.unregister(proc)


def shutdown(delay_seconds: int = 5) -> dict:
    return execute_command(f"shutdown /s /t {max(0, int(delay_seconds))}", shell="cmd")


def restart(delay_seconds: int = 5) -> dict:
    return execute_command(f"shutdown /r /t {max(0, int(delay_seconds))}", shell="cmd")


def cancel_shutdown() -> dict:
    return execute_command("shutdown /a", shell="cmd")


def list_processes() -> dict:
    procs = [
        {"pid": p.pid, "name": p.name(), "status": p.status()}
        for p in psutil.process_iter(["pid", "name", "status"])
    ]
    return {"processes": procs[:50]}


def kill_process(name: str) -> dict:
    killed = []
    for p in psutil.process_iter(["pid", "name"]):
        if name.lower() in p.info["name"].lower():
            try:
                p.kill()
                killed.append(p.info["name"])
            except Exception:
                pass
    return {"killed": killed}
