import re
import urllib.parse
from pathlib import Path

from agent.tools._ps import q, is_web_url, run as _powershell


def open_website(url: str) -> dict:
    if re.match(r"^[a-z][a-z0-9+.-]*:(?!\d)", url, re.I) and not url.lower().startswith(("http://", "https://")):
        return {"status": "error", "error": f"Not a web address: {url}"}  # file:, ms-settings:, C:\...
    if not url.lower().startswith(("http://", "https://")):
        url = "https://" + url
    # only web addresses: Start-Process on anything else (a path, file:, an .exe) would run it
    if not is_web_url(url):
        return {"status": "error", "error": f"Not a web address: {url}"}
    return _powershell(f"Start-Process {q(url)}")


def google_search(query: str) -> dict:
    url = "https://www.google.com/search?q=" + urllib.parse.quote_plus(query)
    return _powershell(f"Start-Process {q(url)}")


def open_browser(browser: str = "chrome") -> dict:
    browsers = {
        "chrome": "chrome.exe",
        "firefox": "firefox.exe",
        "edge": "msedge.exe",
        "brave": "brave.exe",
    }
    exe = browsers.get(browser.lower())
    if not exe:
        return {"status": "error", "error": f"Unknown browser: {browser}"}
    return _powershell(f"Start-Process {q(exe)}")


def download_file(url: str, dest: str = None) -> dict:
    if not is_web_url(url):
        return {"status": "error", "error": f"Not a web address: {url}"}
    if not dest:
        filename = urllib.parse.unquote(url.split("?")[0].rstrip("/").split("/")[-1]) or "download"
        dest = str(Path.home() / "Downloads" / Path(filename).name)
    return _powershell(f"Invoke-WebRequest -Uri {q(url)} -OutFile {q(dest)}", timeout=300)
