"""Browser shortcuts for the phone's browser bar.

They press the browser's own keys in the browser that is on screen, so they work in any profile. The AI's browser automation
(the NeuroDesk extension, /browser/op) works in the same windows and waits while the user has control (control_lock)."""
import time
from urllib.parse import quote_plus, urlsplit

from agent.remote.platform_adapter import PlatformAdapter, RemoteError

BROWSERS = {"chrome", "msedge", "firefox", "brave", "opera", "vivaldi", "safari", "chromium", "google chrome", "microsoft edge"}
ACTIONS = {
    "back": ["alt", "left"], "forward": ["alt", "right"], "refresh": ["f5"], "new_tab": ["ctrl", "t"], "close_tab": ["ctrl", "w"],
    "reopen_tab": ["ctrl", "shift", "t"], "next_tab": ["ctrl", "tab"], "previous_tab": ["ctrl", "shift", "tab"],
    "new_window": ["ctrl", "n"], "address_bar": ["ctrl", "l"], "find": ["ctrl", "f"], "downloads": ["ctrl", "j"],
}
MAC = {"back": ["win", "["], "forward": ["win", "]"], "refresh": ["win", "r"], "downloads": ["win", "shift", "j"],
       "next_tab": ["ctrl", "tab"], "previous_tab": ["ctrl", "shift", "tab"]}


def web_url(text: str) -> str:
    """An http(s) address. Local files and other schemes are refused."""
    value = text.strip()
    if "://" not in value:
        value = "https://" + value
    parts = urlsplit(value)
    if parts.scheme.lower() not in ("http", "https") or not parts.hostname or any(c.isspace() or ord(c) < 32 for c in value):
        raise RemoteError("bad_url", "Enter a web address starting with http or https.")
    return value


class BrowserController:
    def __init__(self, adapter: PlatformAdapter):
        self._os = adapter

    @staticmethod
    def _is_browser(window) -> bool:
        return window.process.removesuffix(".exe") in BROWSERS

    def _focus_browser(self) -> None:
        if self._is_browser(self._os.active_window()):
            return
        found = next((w for w in self._os.windows() if self._is_browser(w)), None)  # front-most first
        if found is None:
            raise RemoteError("no_browser", "No browser is open. Open one first, or go to an address.")
        self._os.window_action(found.id, "focus")
        time.sleep(0.15)
        if not self._is_browser(self._os.active_window()):
            raise RemoteError("no_focus", "The browser would not come to the front, so nothing was pressed.")

    def run(self, action: str, value: str = "") -> dict:
        if action in ("navigate", "search"):
            if not value.strip():
                raise RemoteError("bad_args", "Type an address or search words.")
            url = web_url(value) if action == "navigate" else f"https://www.google.com/search?q={quote_plus(value.strip())}"
            self._os.open_url(url)
            return {"url": url}
        if action not in ACTIONS:
            raise RemoteError("bad_args", "Unknown browser action.")
        keys = ACTIONS[action]
        if self._os.name == "macos":
            keys = MAC.get(action, ["win" if k == "ctrl" else k for k in keys])
        self._focus_browser()
        self._os.combo(keys)
        return {}
