import subprocess
import sys


def _powershell(script: str) -> dict:
    result = subprocess.run(
        ["powershell", "-NonInteractive", "-Command", script],
        capture_output=True, text=True, timeout=30
    )
    return {
        "stdout": result.stdout.strip(),
        "stderr": result.stderr.strip(),
        "exit_code": result.returncode,
        "status": "success" if result.returncode == 0 else "error",
    }


def open_app(name: str) -> dict:
    return _powershell(f'Start-Process "{name}"')


def close_app(name: str) -> dict:
    return _powershell(f'Stop-Process -Name "{name}" -Force -ErrorAction SilentlyContinue')


def install_app(name: str) -> dict:
    return _powershell(
        f'winget install --id "{name}" --accept-package-agreements --accept-source-agreements -e'
    )


def uninstall_app(name: str) -> dict:
    return _powershell(f'winget uninstall --name "{name}" --accept-source-agreements')


def list_installed() -> dict:
    result = _powershell('winget list --accept-source-agreements')
    if result.get("status") != "success":
        # winget failing (no internet, not installed, source unavailable, ...)
        # prints its error to stdout, not stderr — without this check that
        # error text gets parsed as if each line were an installed app name.
        return {"apps": [], "error": result.get("stdout") or result.get("stderr") or "winget failed"}
    apps = [line.strip() for line in result.get("stdout", "").splitlines() if line.strip()]
    return {"apps": apps[:50]}


def is_running(name: str) -> dict:
    result = _powershell(f'(Get-Process -Name "{name}" -ErrorAction SilentlyContinue) -ne $null')
    running = result.get("stdout", "").strip().lower() == "true"
    return {"name": name, "running": running}
