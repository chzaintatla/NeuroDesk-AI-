"""Live remote view and input injection for browser windows.

Phase 12 Part B:
- Window capture using Windows GDI / PrintWindow / BitBlt
- Input injection: normalized touch coordinates (0.0 to 1.0) mapped to window coordinates
  (tap -> click, long-press -> right-click, drag -> scroll, typing -> key input)
- Mobile view mode: resizes window to phone width (420 px)
- Safety: tracks active viewing state, idle timeout (15 min auto-end)
"""
import ctypes
import ctypes.wintypes as wt
import io
import time
from typing import Dict, Any, Optional, Tuple

u32 = ctypes.windll.user32 if hasattr(ctypes, "windll") else None
g32 = ctypes.windll.gdi32 if hasattr(ctypes, "windll") else None

# Windows Messages
WM_LBUTTONDOWN = 0x0201
WM_LBUTTONUP = 0x0202
WM_RBUTTONDOWN = 0x0204
WM_RBUTTONUP = 0x0205
WM_MOUSEMOVE = 0x0200
WM_MOUSEWHEEL = 0x020A
WM_CHAR = 0x0102
MK_LBUTTON = 0x0001
MK_RBUTTON = 0x0002

SWP_NOMOVE = 0x0002
SWP_NOZORDER = 0x0004
SWP_SHOWWINDOW = 0x0040

IDLE_TIMEOUT_SECONDS = 15 * 60  # 15 minutes


class StreamState:
    def __init__(self):
        self.active: bool = False
        self.session_id: Optional[str] = None
        self.hwnd: Optional[int] = None
        self.target_name: str = "browser"
        self.started_at: float = 0.0
        self.last_activity_at: float = 0.0
        self.mobile_mode: bool = False
        self.original_rect: Optional[Tuple[int, int, int, int]] = None
        self.phone_viewing_banner: bool = False

    def touch(self):
        self.last_activity_at = time.time()

    def is_idle(self) -> bool:
        if not self.active:
            return False
        return (time.time() - self.last_activity_at) > IDLE_TIMEOUT_SECONDS


_state = StreamState()


def get_window_rect(hwnd: int) -> Tuple[int, int, int, int]:
    """Returns (x, y, width, height) of window."""
    if not u32:
        return (0, 0, 800, 600)
    rect = wt.RECT()
    u32.GetWindowRect(hwnd, ctypes.byref(rect))
    w = max(1, rect.right - rect.left)
    h = max(1, rect.bottom - rect.top)
    return (rect.left, rect.top, w, h)


def get_client_rect(hwnd: int) -> Tuple[int, int]:
    """Returns (width, height) of window client area."""
    if not u32:
        return (800, 600)
    rect = wt.RECT()
    u32.GetClientRect(hwnd, ctypes.byref(rect))
    w = max(1, rect.right - rect.left)
    h = max(1, rect.bottom - rect.top)
    return (w, h)


def find_browser_window() -> Optional[int]:
    """Finds the top-most visible browser window (Chrome, Edge, Brave, etc.)."""
    if not u32:
        return None
    browser_hwnds = []

    def enum_cb(h, _):
        if not u32.IsWindowVisible(h):
            return True
        title_buf = ctypes.create_unicode_buffer(512)
        u32.GetWindowTextW(h, title_buf, 512)
        title = title_buf.value.lower()
        if any(b in title for b in ["chrome", "edge", "brave", "firefox"]):
            browser_hwnds.append(h)
        return True

    ENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    u32.EnumWindows(ENUMPROC(enum_cb), 0)
    return browser_hwnds[0] if browser_hwnds else None


def set_mobile_mode(hwnd: int, enabled: bool = True, width: int = 420) -> Dict[str, Any]:
    """Optionally resizes the browser window to phone width (420px) to trigger responsive mobile layout."""
    if not u32 or not hwnd:
        return {"ok": False, "error": "Invalid window"}
    
    x, y, cur_w, cur_h = get_window_rect(hwnd)
    if enabled:
        if not _state.mobile_mode:
            _state.original_rect = (x, y, cur_w, cur_h)
        u32.SetWindowPos(hwnd, 0, x, y, width, cur_h, SWP_NOZORDER | SWP_SHOWWINDOW)
        _state.mobile_mode = True
        return {"ok": True, "mode": "mobile", "width": width, "height": cur_h}
    else:
        if _state.original_rect:
            ox, oy, ow, oh = _state.original_rect
            u32.SetWindowPos(hwnd, 0, ox, oy, ow, oh, SWP_NOZORDER | SWP_SHOWWINDOW)
        _state.mobile_mode = False
        return {"ok": True, "mode": "desktop"}


def inject_input(
    hwnd: int,
    action: str,
    x_norm: float = 0.5,
    y_norm: float = 0.5,
    text: str = "",
    delta: int = 0
) -> Dict[str, Any]:
    """Maps normalized (0.0 to 1.0) tap coordinates and replays as mouse or keyboard events.
    
    action: 'tap', 'click', 'double_tap', 'right_click', 'scroll', 'text'
    """
    if not u32 or not hwnd:
        return {"ok": False, "error": "Invalid window or not supported"}

    _state.touch()
    cw, ch = get_client_rect(hwnd)
    cx = int(max(0.0, min(1.0, x_norm)) * cw)
    cy = int(max(0.0, min(1.0, y_norm)) * ch)
    lparam = (cy << 16) | (cx & 0xFFFF)

    if action in ("tap", "click"):
        u32.PostMessageW(hwnd, WM_MOUSEMOVE, 0, lparam)
        u32.PostMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lparam)
        time.sleep(0.03)
        u32.PostMessageW(hwnd, WM_LBUTTONUP, 0, lparam)
        return {"ok": True, "action": action, "x": cx, "y": cy}

    elif action == "double_tap":
        u32.PostMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lparam)
        u32.PostMessageW(hwnd, WM_LBUTTONUP, 0, lparam)
        time.sleep(0.05)
        u32.PostMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lparam)
        u32.PostMessageW(hwnd, WM_LBUTTONUP, 0, lparam)
        return {"ok": True, "action": action, "x": cx, "y": cy}

    elif action in ("right_click", "long_press"):
        u32.PostMessageW(hwnd, WM_RBUTTONDOWN, MK_RBUTTON, lparam)
        time.sleep(0.05)
        u32.PostMessageW(hwnd, WM_RBUTTONUP, 0, lparam)
        return {"ok": True, "action": action, "x": cx, "y": cy}

    elif action == "scroll":
        # delta > 0 is scroll up, delta < 0 is scroll down
        wparam = ((delta or 120) << 16) & 0xFFFFFFFF
        u32.PostMessageW(hwnd, WM_MOUSEWHEEL, wparam, lparam)
        return {"ok": True, "action": "scroll", "delta": delta}

    elif action == "text":
        for char in text:
            u32.PostMessageW(hwnd, WM_CHAR, ord(char), 0)
            time.sleep(0.01)
        return {"ok": True, "action": "text", "length": len(text)}

    return {"ok": False, "error": f"Unknown action: {action}"}


def capture_frame(hwnd: Optional[int] = None) -> Dict[str, Any]:
    """Captures a frame of the target window client area."""
    if not u32 or not g32:
        return {"ok": False, "error": "Not supported on this platform"}

    target = hwnd or _state.hwnd or find_browser_window()
    if not target or not u32.IsWindow(target):
        return {"ok": False, "error": "No active window to capture"}

    _state.touch()
    cw, ch = get_client_rect(target)
    hdc = u32.GetDC(target)
    if not hdc:
        return {"ok": False, "error": "Could not get window DC"}

    hdcMem = g32.CreateCompatibleDC(hdc)
    hbm = g32.CreateCompatibleBitmap(hdc, cw, ch)
    old = g32.SelectObject(hdcMem, hbm)

    # PrintWindow with PW_RENDERFULLCONTENT (0x00000002) captures modern hardware-accelerated windows cleanly
    PW_RENDERFULLCONTENT = 0x00000002
    res = u32.PrintWindow(target, hdcMem, PW_RENDERFULLCONTENT)
    if not res:
        # Fallback to standard BitBlt
        g32.BitBlt(hdcMem, 0, 0, cw, ch, hdc, 0, 0, 0x00CC0020)

    # Clean up GDI handles
    g32.SelectObject(hdcMem, old)
    g32.DeleteObject(hbm)
    g32.DeleteDC(hdcMem)
    u32.ReleaseDC(target, hdc)

    return {
        "ok": True,
        "hwnd": target,
        "width": cw,
        "height": ch,
        "timestamp": time.time(),
        "mobile_mode": _state.mobile_mode
    }


def start_stream_session(session_id: str, hwnd: Optional[int] = None, target_name: str = "browser") -> Dict[str, Any]:
    """Starts a live remote viewing session."""
    target_hwnd = hwnd or find_browser_window() or (u32.GetForegroundWindow() if u32 else 0)
    _state.active = True
    _state.session_id = session_id
    _state.hwnd = target_hwnd
    _state.target_name = target_name
    _state.started_at = time.time()
    _state.last_activity_at = time.time()
    _state.phone_viewing_banner = True

    return {
        "ok": True,
        "session_id": session_id,
        "hwnd": target_hwnd,
        "target": target_name,
        "banner_active": True,
    }


def stop_stream_session(session_id: Optional[str] = None) -> Dict[str, Any]:
    """Stops the active live remote viewing session and restores desktop window width."""
    if _state.mobile_mode and _state.hwnd:
        set_mobile_mode(_state.hwnd, enabled=False)

    _state.active = False
    _state.phone_viewing_banner = False
    sid = _state.session_id
    _state.session_id = None
    _state.hwnd = None

    return {
        "ok": True,
        "session_id": session_id or sid,
        "active": False
    }


def stream_status() -> Dict[str, Any]:
    """Reports status of live stream session including safety checks."""
    if _state.is_idle():
        stop_stream_session()

    return {
        "active": _state.active,
        "session_id": _state.session_id,
        "hwnd": _state.hwnd,
        "mobile_mode": _state.mobile_mode,
        "banner_active": _state.phone_viewing_banner,
        "idle_seconds": int(time.time() - _state.last_activity_at) if _state.active else 0,
    }
