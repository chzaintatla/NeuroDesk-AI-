from agent.tools._ps import q, run as _powershell


def open_app(name: str) -> dict:
    return _powershell(f"Start-Process {q(name)}")


def close_app(name: str) -> dict:
    return _powershell(f"Stop-Process -Name {q(name)} -Force -ErrorAction SilentlyContinue")


def install_app(name: str) -> dict:
    return _powershell(
        f"winget install --id {q(name)} --accept-package-agreements --accept-source-agreements -e", timeout=600
    )


def uninstall_app(name: str) -> dict:
    return _powershell(f"winget uninstall --name {q(name)} --accept-source-agreements", timeout=600)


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
    result = _powershell(f"(Get-Process -Name {q(name)} -ErrorAction SilentlyContinue) -ne $null")
    running = result.get("stdout", "").strip().lower() == "true"
    return {"name": name, "running": running}
