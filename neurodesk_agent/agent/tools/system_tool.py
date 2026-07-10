import subprocess
import psutil
import platform


def get_system_info() -> dict:
    mem = psutil.virtual_memory()
    disk = psutil.disk_usage("/")
    return {
        "os": platform.system(),
        "os_version": platform.version(),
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


def execute_command(cmd: str, shell: str = "powershell") -> dict:
    try:
        if shell == "powershell":
            result = subprocess.run(
                ["powershell", "-NonInteractive", "-Command", cmd],
                capture_output=True, text=True, timeout=60
            )
        else:
            result = subprocess.run(
                cmd, shell=True, capture_output=True, text=True, timeout=60
            )
        return {
            "stdout": result.stdout.strip(),
            "stderr": result.stderr.strip(),
            "exit_code": result.returncode,
            "status": "success" if result.returncode == 0 else "error",
        }
    except subprocess.TimeoutExpired:
        return {"error": "Command timed out", "status": "error", "exit_code": -1}
    except Exception as e:
        return {"error": str(e), "status": "error", "exit_code": -1}


def shutdown(delay_seconds: int = 5) -> dict:
    return execute_command(f"shutdown /s /t {delay_seconds}", shell="cmd")


def restart(delay_seconds: int = 5) -> dict:
    return execute_command(f"shutdown /r /t {delay_seconds}", shell="cmd")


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
