"""Live remote view of one browser window, and input into it (Phase 12 Part B, the PC side).

The phone sees the browser window as pictures (JPEG frames of that one window, never the whole desktop) and its taps are
replayed here as real mouse and keyboard input. Safety rules enforced in this file, whatever calls it:
  * only a browser window can be viewed or controlled (checked by the program that owns it, not by its title);
  * input is accepted only while a session is open, and only goes into that session's window;
  * one session at a time; it ends by itself after 15 minutes without activity;
  * Emergency Stop refuses new sessions and input, and ends a running one;
  * the desktop app shows a "phone is viewing" banner from `stream_status()` and can end the session.
"""
import base64
import ctypes
import ctypes.wintypes as wt
import io
import os
import threading
import time
from typing import Any, Dict, Optional, Tuple

from agent.services import stop_control

try:
    import psutil
except ImportError:
    psutil = None

u32 = ctypes.windll.user32 if os.name == "nt" else None
g32 = ctypes.windll.gdi32 if os.name == "nt" else None

IDLE_TIMEOUT_SECONDS = 15 * 60
BROWSER_EXES = {"chrome.exe", "msedge.exe", "brave.exe", "firefox.exe", "opera.exe", "vivaldi.exe"}
SWP_NOZORDER, SWP_SHOWWINDOW = 0x0004, 0x0040
MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_WHEEL = 0x0002, 0x0004, 0x0008, 0x0010, 0x0800
KEYEVENTF_UNICODE, KEYEVENTF_KEYUP, INPUT_KEYBOARD = 0x0004, 0x0002, 1
SW_SHOWNOACTIVATE, SW_RESTORE = 4, 9
NAMED_KEYS = {"enter", "backspace", "tab", "escape", "esc", "delete", "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "space",
              "f5", "alt+left", "alt+right", "ctrl+=", "ctrl+-", "ctrl+0"}  # the last ones: reload, back, forward, zoom in / out / reset
_VK_EXTRA = {"pageup": 0x21, "pagedown": 0x22}


class StreamState:
    def __init__(self):
        self.active = False
        self.session_id: Optional[str] = None
        self.hwnd: Optional[int] = None
        self.target_name = "browser"
        self.started_at = 0.0
        self.last_activity_at = 0.0
        self.mobile_mode = False
        self.original_rect: Optional[Tuple[int, int, int, int]] = None
        self.phone_viewing_banner = False
        self.ended_reason: Optional[str] = None

    def touch(self):
        self.last_activity_at = time.time()

    def is_idle(self) -> bool:
        return self.active and (time.time() - self.last_activity_at) > IDLE_TIMEOUT_SECONDS


_state = StreamState()
_lock = threading.RLock()


def _desktop_session_open() -> bool:
    from agent.remote import remote_server
    return remote_server.busy()


# ---------------------------------------------------------------- windows

def _exe_name(hwnd: int) -> str:
    if not u32 or psutil is None:
        return ""
    pid = wt.DWORD()
    u32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    try:
        return psutil.Process(pid.value).name().lower()
    except Exception:
        return ""


def is_browser_window(hwnd: int) -> bool:
    return bool(u32 and hwnd and u32.IsWindow(hwnd) and u32.IsWindowVisible(hwnd) and _exe_name(hwnd) in BROWSER_EXES)


def find_browser_window() -> Optional[int]:
    """The browser window in front, else the largest visible one (found by the program that owns it, not by its title)."""
    if not u32:
        return None
    fg = u32.GetForegroundWindow()
    if is_browser_window(fg):
        return int(fg)
    found = []

    def cb(h, _):
        if u32.IsWindowVisible(h) and not u32.GetWindow(h, 4) and is_browser_window(h):  # 4 = GW_OWNER
            r = wt.RECT()
            u32.GetWindowRect(h, ctypes.byref(r))
            found.append(((r.right - r.left) * (r.bottom - r.top), int(h)))
        return True

    u32.EnumWindows(ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)(cb), 0)
    return max(found)[1] if found else None


def get_window_rect(hwnd: int) -> Tuple[int, int, int, int]:
    if not u32:
        return (0, 0, 800, 600)
    r = wt.RECT()
    u32.GetWindowRect(hwnd, ctypes.byref(r))
    return (r.left, r.top, max(1, r.right - r.left), max(1, r.bottom - r.top))


def get_client_rect(hwnd: int) -> Tuple[int, int]:
    if not u32:
        return (800, 600)
    r = wt.RECT()
    u32.GetClientRect(hwnd, ctypes.byref(r))
    return (max(1, r.right - r.left), max(1, r.bottom - r.top))


def set_mobile_mode(hwnd: int, enabled: bool = True, width: int = 420) -> Dict[str, Any]:
    """Resize the browser window to phone width, so sites show their phone layout; undo restores the old size."""
    if not u32 or not hwnd or not is_browser_window(hwnd):
        return {"ok": False, "code": "not_browser", "error": "Only a browser window can be resized for the phone."}
    x, y, w, h = get_window_rect(hwnd)
    if enabled:
        if not _state.mobile_mode:
            _state.original_rect = (x, y, w, h)
        width = max(320, min(int(width), 700))
        u32.SetWindowPos(hwnd, 0, x, y, width, h, SWP_NOZORDER | SWP_SHOWWINDOW)
        _state.mobile_mode = True
        actual = get_window_rect(hwnd)[2]  # browsers keep a minimum width (about 500 px), so say what it really is
        return {"ok": True, "mode": "mobile", "width": actual, "requested_width": width, "height": h}
    if _state.original_rect:
        ox, oy, ow, oh = _state.original_rect
        u32.SetWindowPos(hwnd, 0, ox, oy, ow, oh, SWP_NOZORDER | SWP_SHOWWINDOW)
    _state.mobile_mode = False
    return {"ok": True, "mode": "desktop"}


# ---------------------------------------------------------------- capture

class _BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [("biSize", wt.DWORD), ("biWidth", wt.LONG), ("biHeight", wt.LONG), ("biPlanes", wt.WORD), ("biBitCount", wt.WORD),
                ("biCompression", wt.DWORD), ("biSizeImage", wt.DWORD), ("biXPelsPerMeter", wt.LONG), ("biYPelsPerMeter", wt.LONG),
                ("biClrUsed", wt.DWORD), ("biClrImportant", wt.DWORD)]


def _grab(hwnd: int) -> Optional[Tuple[bytes, int, int]]:
    """The window's client area as raw BGRA bytes (what PrintWindow renders, also when it is behind other windows)."""
    cw, ch = get_client_rect(hwnd)
    hdc = u32.GetDC(hwnd)
    if not hdc:
        return None
    mem = g32.CreateCompatibleDC(hdc)
    bmp = g32.CreateCompatibleBitmap(hdc, cw, ch)
    old = g32.SelectObject(mem, bmp)
    try:
        if not u32.PrintWindow(hwnd, mem, 0x2 | 0x1):  # PW_RENDERFULLCONTENT | PW_CLIENTONLY
            g32.BitBlt(mem, 0, 0, cw, ch, hdc, 0, 0, 0x00CC0020)
        info = _BITMAPINFOHEADER(ctypes.sizeof(_BITMAPINFOHEADER), cw, -ch, 1, 32, 0, 0, 0, 0, 0, 0)
        buf = ctypes.create_string_buffer(cw * ch * 4)
        if not g32.GetDIBits(mem, bmp, 0, ch, buf, ctypes.byref(info), 0):
            return None
        return buf.raw, cw, ch
    finally:
        g32.SelectObject(mem, old)
        g32.DeleteObject(bmp)
        g32.DeleteDC(mem)
        u32.ReleaseDC(hwnd, hdc)


def encode_jpeg(bgra: bytes, w: int, h: int, max_width: int = 720, quality: int = 60) -> Tuple[bytes, int, int]:
    from PIL import Image
    img = Image.frombuffer("RGBA", (w, h), bgra, "raw", "BGRA", 0, 1).convert("RGB")
    if w > max_width:
        img = img.resize((max_width, max(1, round(h * max_width / w))), Image.BILINEAR)
    out = io.BytesIO()
    img.save(out, "JPEG", quality=max(20, min(int(quality), 90)), optimize=False)
    return out.getvalue(), img.width, img.height


def capture_frame(hwnd: Optional[int] = None, max_width: int = 720, quality: int = 60) -> Dict[str, Any]:
    """One picture of the session's window as base64 JPEG. Without a session it refuses: nothing is captured unasked."""
    if not u32:
        return {"ok": False, "code": "unsupported", "error": "Not supported on this platform."}
    with _lock:
        _end_if_idle()
        if not _state.active or not _state.hwnd:
            return {"ok": False, "code": "no_session", "error": "No remote view is open."}
        target = _state.hwnd
        if not u32.IsWindow(target):
            _stop("window_closed")
            return {"ok": False, "code": "window_closed", "error": "The browser window was closed."}
        _state.touch()
    if u32.IsIconic(target):
        u32.ShowWindow(target, SW_SHOWNOACTIVATE)  # a minimised window draws nothing: bring it back without taking focus
        time.sleep(0.2)
    grabbed = _grab(target)
    if not grabbed:
        return {"ok": False, "code": "capture_failed", "error": "The window could not be captured."}
    data, w, h = encode_jpeg(*grabbed, max_width=max_width, quality=quality)
    return {"ok": True, "hwnd": target, "width": w, "height": h, "source_width": grabbed[1], "source_height": grabbed[2], "bytes": len(data),
            "image_base64": base64.b64encode(data).decode("ascii"), "timestamp": time.time(), "mobile_mode": _state.mobile_mode}


# ---------------------------------------------------------------- input

class _KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wt.WORD), ("wScan", wt.WORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD), ("dwExtraInfo", ctypes.c_size_t)]


class _MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wt.LONG), ("dy", wt.LONG), ("mouseData", wt.DWORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD), ("dwExtraInfo", ctypes.c_size_t)]


class _INPUT(ctypes.Structure):
    class _U(ctypes.Union):
        _fields_ = [("ki", _KEYBDINPUT), ("mi", _MOUSEINPUT)]
    _anonymous_ = ("u",)
    _fields_ = [("type", wt.DWORD), ("u", _U)]


def _type_text(text: str) -> None:
    """Types characters (any language) as real keystrokes, one Unicode code unit at a time."""
    for ch in text:
        data = ch.encode("utf-16-le")
        for i in range(0, len(data), 2):
            code = data[i] | (data[i + 1] << 8)
            down = _INPUT(INPUT_KEYBOARD, _INPUT._U(ki=_KEYBDINPUT(0, code, KEYEVENTF_UNICODE, 0, 0)))
            up = _INPUT(INPUT_KEYBOARD, _INPUT._U(ki=_KEYBDINPUT(0, code, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP, 0, 0)))
            u32.SendInput(1, ctypes.byref(down), ctypes.sizeof(_INPUT))
            u32.SendInput(1, ctypes.byref(up), ctypes.sizeof(_INPUT))
        time.sleep(0.008)


def to_screen_point(origin: Tuple[int, int], client: Tuple[int, int], x_norm: float, y_norm: float) -> Tuple[int, int]:
    """A tap at (0..1, 0..1) of the picture -> the screen pixel of that spot in the window's client area."""
    cw, ch = client
    return (origin[0] + int(round(max(0.0, min(1.0, float(x_norm))) * (cw - 1))), origin[1] + int(round(max(0.0, min(1.0, float(y_norm))) * (ch - 1))))


def _client_origin(hwnd: int) -> Tuple[int, int]:
    pt = wt.POINT(0, 0)
    u32.ClientToScreen(hwnd, ctypes.byref(pt))
    return pt.x, pt.y


def _bring_to_front(hwnd: int) -> bool:
    """Windows only lets the program the user is working in take the front; attaching to that program's input thread (and a tap of
    Alt) is the documented way for a remote-control tool to do it."""
    if u32.IsIconic(hwnd):
        u32.ShowWindow(hwnd, SW_RESTORE)
    for _ in range(3):
        if int(u32.GetForegroundWindow() or 0) == hwnd:
            return True
        k32 = ctypes.windll.kernel32
        fg = u32.GetForegroundWindow()
        fg_thread = u32.GetWindowThreadProcessId(fg, None) if fg else 0
        me = k32.GetCurrentThreadId()
        attached = bool(fg_thread and fg_thread != me and u32.AttachThreadInput(me, fg_thread, True))
        try:
            u32.keybd_event(0x12, 0, 0, 0)  # Alt down / up: lifts the foreground lock
            u32.keybd_event(0x12, 0, 2, 0)
            u32.BringWindowToTop(hwnd)
            u32.SetForegroundWindow(hwnd)
        finally:
            if attached:
                u32.AttachThreadInput(me, fg_thread, False)
        time.sleep(0.12)
    return int(u32.GetForegroundWindow() or 0) == hwnd


def inject_input(hwnd: Optional[int], action: str, x_norm: float = 0.5, y_norm: float = 0.5, text: str = "", delta: int = 0, key: str = "") -> Dict[str, Any]:
    """tap / double_tap / right_click (long press) / scroll / text / key, into the session's window only. `hwnd` is ignored: the
    phone cannot aim input at another window."""
    if not u32:
        return {"ok": False, "code": "unsupported", "error": "Not supported on this platform."}
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    if _desktop_session_open():  # above all it must never be able to answer that session's approval question
        return {"ok": False, "code": "busy", "error": "A remote desktop session is open on this PC."}
    with _lock:
        _end_if_idle()
        if not _state.active or not _state.hwnd:
            return {"ok": False, "code": "no_session", "error": "No remote view is open, so input is refused."}
        target = _state.hwnd
        if not is_browser_window(target):
            _stop("window_closed")
            return {"ok": False, "code": "window_closed", "error": "The browser window is gone."}
        _state.touch()
    if not _bring_to_front(target):
        return {"ok": False, "code": "no_focus", "error": "Windows would not bring the browser to the front, so the input was not sent."}
    sx, sy = to_screen_point(_client_origin(target), get_client_rect(target), x_norm, y_norm)

    if action in ("tap", "click", "double_tap", "right_click", "long_press", "scroll"):
        u32.SetCursorPos(sx, sy)
        time.sleep(0.02)
    if action in ("tap", "click"):
        u32.mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0)
        time.sleep(0.03)
        u32.mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0)
    elif action == "double_tap":
        for _ in range(2):
            u32.mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0)
            u32.mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0)
            time.sleep(0.05)
    elif action in ("right_click", "long_press"):
        u32.mouse_event(MOUSEEVENTF_RIGHTDOWN, 0, 0, 0, 0)
        time.sleep(0.04)
        u32.mouse_event(MOUSEEVENTF_RIGHTUP, 0, 0, 0, 0)
    elif action == "scroll":
        u32.mouse_event(MOUSEEVENTF_WHEEL, 0, 0, ctypes.c_ulong(int(delta or 120) & 0xFFFFFFFF).value, 0)  # > 0 up, < 0 down
    elif action == "text":
        if len(text) > 500:
            return {"ok": False, "code": "too_long", "error": "At most 500 characters at a time."}
        _type_text(text)
        return {"ok": True, "action": "text", "length": len(text)}
    elif action == "key":
        k = (key or "").lower()
        if k not in NAMED_KEYS and not (k.startswith("ctrl+") and len(k) == 6 and k[-1].isalpha()):
            return {"ok": False, "code": "bad_args", "error": "Unknown key."}
        from agent.services import desktop_control as dc
        dc.press_keys(k)  # the user's own key: it never waits for the AI's control lock
        return {"ok": True, "action": "key", "key": k}
    else:
        return {"ok": False, "code": "bad_args", "error": f"Unknown action: {action}"}
    return {"ok": True, "action": action, "x": sx, "y": sy}


# ---------------------------------------------------------------- session

def start_stream_session(session_id: str, hwnd: Optional[int] = None, target_name: str = "browser") -> Dict[str, Any]:
    if not u32:
        return {"ok": False, "code": "unsupported", "error": "Not supported on this platform."}
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    if _desktop_session_open():
        return {"ok": False, "code": "busy", "error": "A remote desktop session is open on this PC. End it first."}
    if target_name != "browser":
        return {"ok": False, "code": "unsupported", "error": "Only a browser window can be shared for now."}
    with _lock:
        _end_if_idle()
        if _state.active and _state.session_id != session_id:
            return {"ok": False, "code": "busy", "error": "A remote view is already open. End it first."}
        target = hwnd or find_browser_window()
        if not target or not is_browser_window(target):
            return {"ok": False, "code": "no_browser", "error": "There is no open browser window to share."}
        _state.active, _state.session_id, _state.hwnd, _state.target_name = True, session_id, int(target), target_name
        _state.started_at = _state.last_activity_at = time.time()
        _state.phone_viewing_banner, _state.ended_reason = True, None
    threading.Thread(target=_watchdog, args=(session_id,), daemon=True).start()
    return {"ok": True, "session_id": session_id, "hwnd": int(target), "target": target_name, "banner_active": True}


def _stop(reason: str) -> None:
    if _state.mobile_mode and _state.hwnd and u32 and u32.IsWindow(_state.hwnd):
        set_mobile_mode(_state.hwnd, enabled=False)
    _state.active, _state.phone_viewing_banner, _state.session_id, _state.hwnd, _state.ended_reason = False, False, None, None, reason


def _end_if_idle() -> None:
    if _state.is_idle():
        _stop("idle_timeout")
    elif _state.active and stop_control.is_stopped():
        _stop("emergency_stop")


def _watchdog(session_id: str) -> None:
    """Ends the session by itself when nobody uses it (15 minutes) or Emergency Stop is pressed, so the banner never lingers."""
    while True:
        time.sleep(2)
        with _lock:
            if not _state.active or _state.session_id != session_id:
                return
            _end_if_idle()
            if not _state.active:
                return


def stop_stream_session(session_id: Optional[str] = None, reason: str = "user_stopped") -> Dict[str, Any]:
    with _lock:
        sid = _state.session_id
        if session_id and sid and session_id != sid:
            return {"ok": False, "code": "unknown_session", "error": "That session is not the one open."}
        _stop(reason)
    return {"ok": True, "session_id": session_id or sid, "active": False}


def stream_status() -> Dict[str, Any]:
    with _lock:
        _end_if_idle()
        title = ""
        if _state.active and _state.hwnd and u32 and u32.IsWindow(_state.hwnd):
            buf = ctypes.create_unicode_buffer(256)
            u32.GetWindowTextW(_state.hwnd, buf, 256)
            title = buf.value
        from agent.services import rtc_view  # imported here: rtc_view imports this module
        return {**rtc_view.peer_info(_state.session_id), "active": _state.active, "session_id": _state.session_id, "hwnd": _state.hwnd, "window_title": title, "mobile_mode": _state.mobile_mode,
                "banner_active": _state.phone_viewing_banner, "idle_seconds": int(time.time() - _state.last_activity_at) if _state.active else 0,
                "ended_reason": _state.ended_reason, "idle_limit_seconds": IDLE_TIMEOUT_SECONDS}
