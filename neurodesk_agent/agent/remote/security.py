"""Checks on everything that comes from the network, whichever way it came (data channel or server).

parse()      the only event shapes that exist; anything else is refused.
risk()       why an event needs the user's confirmation first. A remote-control tool cannot know what a click means, so this
             works from where it lands (a terminal, an admin tool, a payment page) and what was just typed. A guard against
             accidents and a second look, not a sandbox: the user was given the whole desktop.
check_url()  the agent only ever opens a signalling socket over TLS, or to this PC."""
import math
import re
from typing import Dict, Optional, Tuple
from urllib.parse import urlsplit

from agent.remote import browser_controller, window_manager
from agent.remote.keyboard_controller import combination, normalise
from agent.remote.platform_adapter import RemoteError, WindowInfo

MAX_TEXT = 2000
MAX_MESSAGE = 64 * 1024


def _num(low, high, whole=False):
    def check(v):
        if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or not low <= v <= high:
            raise ValueError
        return int(v) if whole else float(v)
    return check


def _str(limit, empty=False):
    def check(v):
        if not isinstance(v, str) or len(v) > limit or "\x00" in v or (not empty and not v):
            raise ValueError
        return v
    return check


def _one_of(*values):
    def check(v):
        if not isinstance(v, str) or v not in values:
            raise ValueError
        return v
    return check


def _bool(v):
    if not isinstance(v, bool):
        raise ValueError
    return v


def _key(v):
    return normalise(_str(20)(v))


def _keys(v):
    if not isinstance(v, list) or not 1 <= len(v) <= 6:
        raise ValueError
    return combination([_str(20)(k) for k in v])


P, D, W = _num(0, 1), _num(-1, 1), _num(-2400, 2400, True)
ID = _num(1, 2 ** 63 - 1, True)
BUTTON = _one_of("left", "right", "middle")
POINT = {"x": P, "y": P}

# event -> (required fields, optional fields)
EVENTS: Dict[str, Tuple[dict, dict]] = {
    "mouse_move": ({}, {**POINT, "dx": D, "dy": D}),
    "mouse_click": ({}, {**POINT, "button": BUTTON}),
    "mouse_double_click": ({}, {**POINT, "after_click": _bool}),
    "mouse_right_click": ({}, POINT),
    "mouse_down": ({}, {**POINT, "button": BUTTON}),
    "mouse_up": ({}, {**POINT, "button": BUTTON}),
    "mouse_drag": ({**POINT, "to_x": P, "to_y": P}, {"button": BUTTON}),
    "mouse_scroll": ({}, {**POINT, "dx": W, "dy": W}),
    "keyboard_type": ({"text": _str(MAX_TEXT)}, {}),
    "keyboard_press": ({"key": _key}, {}),
    "keyboard_shortcut": ({"keys": _keys}, {}),
    "key_down": ({"key": _key}, {}),
    "key_up": ({"key": _key}, {}),
    "window_list": ({}, {}),
    "window_switch": ({"window_id": ID}, {}),
    "window_action": ({"window_id": ID, "action": _one_of(*window_manager.ACTIONS)},
                      {"width": _num(0.2, 1), "height": _num(0.2, 1), "monitor": _num(0, 15, True)}),
    "app_list": ({}, {}),
    "app_open": ({}, {"app_id": _str(300), "name": _str(120)}),
    "app_close": ({}, {"window_id": ID, "name": _str(120)}),
    "browser_action": ({"action": _one_of("navigate", "search", *browser_controller.ACTIONS)}, {"value": _str(2000, True)}),
    "monitor_select": ({"index": _num(0, 15, True)}, {}),
    "quality_change": ({"quality": _one_of("auto", "low", "balanced", "high")}, {}),
    # width / quality: a small, light picture for a slow network; frame: one of the pictures of the low-bandwidth view (not logged one by one)
    "screenshot_request": ({}, {"width": _num(240, 2560, True), "quality": _num(20, 90, True), "frame": _bool}),
    "control_mode_change": ({"mode": _one_of("manual", "ai", "collaborative")}, {}),
    "agent_pause": ({}, {}),
    "agent_resume": ({}, {}),
    "agent_stop": ({}, {}),
    "confirm_action": ({"confirmation_id": _str(64), "approve": _bool}, {}),
    "connection_status": ({}, {"foreground": _bool}),
    "ping": ({}, {"t": _num(0, 2 ** 53)}),
}


def parse(message) -> Tuple[str, dict, Optional[str]]:
    """(event, checked fields, request id). Unknown events and fields, wrong types and out-of-range values are refused."""
    if not isinstance(message, dict) or not isinstance(message.get("type"), str) or message["type"] not in EVENTS:
        raise RemoteError("unknown_event", "Unknown remote event.")
    kind = message["type"]
    data = message.get("data")
    if data is None:
        data = {}
    if not isinstance(data, dict):
        raise RemoteError("bad_event", f"{kind}: the data must be an object.")
    required, optional = EVENTS[kind]
    fields = {**required, **optional}
    if set(data) - set(fields) or set(required) - set(data):
        raise RemoteError("bad_event", f"{kind}: missing or unknown fields.")
    out = {}
    for name, value in data.items():
        try:
            out[name] = fields[name](value)
        except (ValueError, TypeError, OverflowError, RemoteError):
            raise RemoteError("bad_event", f"{kind}: '{name}' is not valid.")
    if ("x" in out) != ("y" in out):
        raise RemoteError("bad_event", f"{kind}: x and y go together.")
    if kind == "mouse_move" and "x" not in out and "dx" not in out and "dy" not in out:
        raise RemoteError("bad_event", "mouse_move: say where to.")
    if kind in ("app_open", "app_close") and not out:
        raise RemoteError("bad_event", f"{kind}: say which app.")
    if kind == "window_action":
        if out["action"] == "resize" and not {"width", "height"} <= set(out):
            raise RemoteError("bad_event", "resize needs a width and a height.")
        if out["action"] == "move" and "monitor" not in out:
            raise RemoteError("bad_event", "move needs a monitor.")
    rid = message.get("id")
    return kind, out, rid if isinstance(rid, str) and len(rid) <= 40 else None


def check_url(url: str) -> str:
    parts = urlsplit(url or "")
    local = parts.hostname in ("127.0.0.1", "localhost", "::1")
    if not parts.hostname or parts.username or parts.password or not (parts.scheme == "https" or (parts.scheme == "http" and local)):
        raise RemoteError("insecure_server", "Remote desktop only connects to the server over HTTPS.")
    return url.rstrip("/")


# ---------------------------------------------------------------- confirmations

TERMINALS = {"cmd", "powershell", "pwsh", "windowsterminal", "conhost", "openconsole", "wt", "bash", "mintty", "wsl", "alacritty",
             "wezterm-gui", "putty", "conemu", "conemu64", "terminal", "iterm2", "gnome-terminal-", "konsole", "xterm", "xfce4-terminal"}
TERMINAL_CLASSES = {"ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS", "mintty", "PseudoConsoleWindow"}
ADMIN = {"regedit", "mmc", "diskpart", "taskmgr", "msconfig", "secpol", "useraccountcontrolsettings", "netplwiz", "securityhealthui",
         "cleanmgr", "systempropertiesadvanced", "disk utility", "gparted"}
FINANCIAL = re.compile(r"\b(check\s?out|payment|pay now|place (your )?order|paypal|stripe|bank|banking|billing|wallet|money transfer|"
                       r"binance|coinbase|jazzcash|easypaisa|payoneer)\b", re.I)
DESTRUCTIVE = re.compile(
    r"(\brm\s+-\w*[rf]|\bremove-item\b|\brd\s+/s|\brmdir\s+/s|\bdel\s+/[sfq]|\bformat\s+[a-z]:|\bdiskpart\b|\bmkfs\b|\bdd\s+if=|"
    r"\bshutdown\b|\b(stop|restart)-computer\b|\breg\s+delete\b|\bbcdedit\b|\btaskkill\b|\bcipher\s+/w|\bvssadmin\b|"
    r"\bgit\s+(reset\s+--hard|clean\s+-\w*f|push\b.*(--force|\s-f\b))|\bdrop\s+(table|database)\b|\brunas\b|\bsudo\b|\bnet\s+user\b|"
    r"\bset-executionpolicy\b|\biex\b|\binvoke-expression\b|\|\s*(sh|bash|powershell|pwsh)\b)", re.I)
CLICKS = {"mouse_click", "mouse_double_click", "mouse_right_click", "mouse_down", "mouse_drag"}


def place(window: WindowInfo) -> str:
    proc = window.process.removesuffix(".exe")
    if proc in TERMINALS or window.cls in TERMINAL_CLASSES:
        return "terminal"
    if proc in ADMIN or (proc == "explorer" and window.cls == "#32770"):  # #32770 in explorer: Run, and Delete confirmations
        return "admin"
    if proc == "explorer":
        return "files"
    if FINANCIAL.search(window.title):
        return "financial"
    return ""


class TypedLine:
    """The current line as typed from the phone, kept in memory only, to notice a destructive command before Enter."""

    def __init__(self):
        self.text = ""

    def note(self, kind: str, e: dict) -> None:
        if kind == "keyboard_type":
            self.text = re.split(r"[\r\n]", self.text + e["text"])[-1][-500:]
        elif kind in ("keyboard_press", "key_down") and e["key"] == "backspace":
            self.text = self.text[:-1]
        elif kind in ("keyboard_press", "key_down") and e["key"] == "enter":
            self.text = ""
        elif kind == "keyboard_shortcut" and "enter" in e["keys"]:
            self.text = ""


def risk(kind: str, e: dict, window: WindowInfo, typed: str = "", held=()) -> Optional[str]:
    """Why this needs a confirmation, or None. `held` = keys the user is holding down, which turn a key into a shortcut."""
    where = place(window)
    keys = set(held)
    text = ""
    if kind in ("keyboard_press", "key_down"):
        keys.add(e["key"])
    elif kind == "keyboard_shortcut":
        keys.update(e["keys"])
    elif kind == "keyboard_type":
        text = e["text"]
        if keys and len(text) == 1:
            keys.add(text.lower())
    elif kind in CLICKS:
        if where == "terminal" and (kind == "mouse_right_click" or e.get("button") in ("right", "middle")):
            return "A right-click in a terminal can paste and run what is on the clipboard."
        if where == "admin":
            return "This clicks in a system administration window."
        if where == "financial":
            return "This clicks on what looks like a payment or banking page."
        return None
    elif kind != "mouse_scroll":
        return None
    submits = ("enter" in keys and kind != "mouse_scroll") or "\n" in text or "\r" in text
    if where == "terminal":
        if submits or ("ctrl" in keys and keys & {"m", "j"}):
            return "This runs the command in the terminal."
        if ("v" in keys and keys & {"ctrl", "win"}) or ("insert" in keys and "shift" in keys):
            return "Pasting into a terminal can run commands."
    if submits and DESTRUCTIVE.search(f"{typed}{text}"):
        return "What you typed looks like a destructive or administrator command."
    if submits or ("space" in keys and kind != "mouse_scroll") or (kind == "keyboard_type" and " " == text):
        if where == "admin":
            return "This confirms something in a system administration window."
        if where == "financial":
            return "This confirms something on what looks like a payment or banking page."
    if "delete" in keys and "shift" in keys:
        return "Shift+Delete deletes permanently."
    if where == "files":
        if "delete" in keys or ("ctrl" in keys and "d" in keys):
            return "This deletes the selected files."
        if "f4" in keys and "alt" in keys and window.cls in ("Progman", "WorkerW"):
            return "This opens the shut down dialog."
    if "l" in keys and "win" in keys:
        return "This locks the PC and ends remote access until someone unlocks it there."
    return None
