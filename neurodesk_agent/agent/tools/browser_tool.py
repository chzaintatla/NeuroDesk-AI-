import subprocess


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


def open_website(url: str) -> dict:
    if not url.startswith("http"):
        url = "https://" + url
    return _powershell(f'Start-Process "{url}"')


def google_search(query: str) -> dict:
    import urllib.parse
    encoded = urllib.parse.quote_plus(query)
    url = f"https://www.google.com/search?q={encoded}"
    return _powershell(f'Start-Process "{url}"')


def open_browser(browser: str = "chrome") -> dict:
    browsers = {
        "chrome": "chrome.exe",
        "firefox": "firefox.exe",
        "edge": "msedge.exe",
        "brave": "brave.exe",
    }
    exe = browsers.get(browser.lower(), f"{browser}.exe")
    return _powershell(f'Start-Process "{exe}"')


def download_file(url: str, dest: str = None) -> dict:
    import os
    from pathlib import Path
    if not dest:
        filename = url.split("/")[-1] or "download"
        dest = str(Path.home() / "Downloads" / filename)
    dest_escaped = dest.replace("\\", "\\\\")
    return _powershell(f'Invoke-WebRequest -Uri "{url}" -OutFile "{dest_escaped}"')
