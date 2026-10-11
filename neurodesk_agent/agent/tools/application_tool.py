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
    """Names of the installed apps (Start menu + uninstall registry, see agent/services/app_inventory.py). The old
    `winget list` text was parsed line by line, so its header rows showed up as "apps" and only 50 were kept."""
    from agent.services.app_inventory import get_installed_applications
    try:
        apps = get_installed_applications()["applications"]
    except Exception as exc:  # discovery must never break the system snapshot
        return {"apps": [], "error": str(exc)}
    return {"apps": [a["name"] for a in apps]}


def is_running(name: str) -> dict:
    result = _powershell(f"(Get-Process -Name {q(name)} -ErrorAction SilentlyContinue) -ne $null")
    running = result.get("stdout", "").strip().lower() == "true"
    return {"name": name, "running": running}
