from agent.tools._ps import q, run as _powershell


def open_app(name: str) -> dict:
    """Starts the app, then brings its window to the top of the screen (a new window usually opens behind the one
    that was active, which looked like "nothing happened")."""
    import re
    import time
    try:
        from agent.services import app_inventory as inv
        before = {w["hwnd"] for w in inv.app_windows()}
    except Exception:
        inv, before = None, set()
    result = _powershell(f"Start-Process {q(name)}")
    if inv is None or result.get("exit_code", 0) != 0:
        return result
    word = re.sub(r"\.exe$", "", name.strip().strip('"'), flags=re.I).lower()
    end = time.time() + 6
    while time.time() < end:
        time.sleep(0.5)
        try:
            wins = inv.app_windows()
        except Exception:
            break
        fresh = [w for w in wins if w["hwnd"] not in before]
        named = [w for w in wins if word and word in (w.get("title") or "").lower()]
        pick = (fresh or named or [None])[-1]
        if pick:
            time.sleep(0.5)
            inv.bring_to_front(pick["hwnd"])
            break
    return result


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
