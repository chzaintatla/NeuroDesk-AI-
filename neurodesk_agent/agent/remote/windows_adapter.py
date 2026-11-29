"""Windows: Win32 for the screen, SendInput for mouse and keyboard, user32 for windows.

Private WinDLL handles are used so the argument types set here cannot change how the rest of the agent calls user32.
Every call that deals in pixels runs DPI-aware on its own thread only; the agent process itself is left as it was."""
import ctypes
import ctypes.wintypes as wt
import functools
import os
import threading
import time
import webbrowser
from typing import List

from agent.remote.platform_adapter import Monitor, PlatformAdapter, RemoteError, WindowInfo

try:
    import psutil
except ImportError:
    psutil = None

u32 = ctypes.WinDLL("user32", use_last_error=True)
g32 = ctypes.WinDLL("gdi32", use_last_error=True)
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
a32 = ctypes.WinDLL("advapi32", use_last_error=True)
wts = ctypes.WinDLL("wtsapi32", use_last_error=True)

LRESULT = ctypes.c_ssize_t


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wt.LONG), ("dy", wt.LONG), ("mouseData", wt.DWORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD), ("extra", ctypes.c_size_t)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wt.WORD), ("wScan", wt.WORD), ("dwFlags", wt.DWORD), ("time", wt.DWORD), ("extra", ctypes.c_size_t)]


class INPUT(ctypes.Structure):
    class _U(ctypes.Union):
        _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT)]
    _anonymous_ = ("u",)
    _fields_ = [("type", wt.DWORD), ("u", _U)]


class MONITORINFO(ctypes.Structure):
    _fields_ = [("cbSize", wt.DWORD), ("rcMonitor", wt.RECT), ("rcWork", wt.RECT), ("dwFlags", wt.DWORD)]


class CURSORINFO(ctypes.Structure):
    _fields_ = [("cbSize", wt.DWORD), ("flags", wt.DWORD), ("hCursor", wt.HANDLE), ("pt", wt.POINT)]


class ICONINFO(ctypes.Structure):
    _fields_ = [("fIcon", wt.BOOL), ("xHotspot", wt.DWORD), ("yHotspot", wt.DWORD), ("hbmMask", wt.HBITMAP), ("hbmColor", wt.HBITMAP)]


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [("biSize", wt.DWORD), ("biWidth", wt.LONG), ("biHeight", wt.LONG), ("biPlanes", wt.WORD), ("biBitCount", wt.WORD),
                ("biCompression", wt.DWORD), ("biSizeImage", wt.DWORD), ("biX", wt.LONG), ("biY", wt.LONG), ("biUsed", wt.DWORD), ("biImportant", wt.DWORD)]


MONITORENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HMONITOR, wt.HDC, ctypes.POINTER(wt.RECT), wt.LPARAM)
WNDENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)


def _sig(dll, name, res, *args):
    f = getattr(dll, name)
    f.restype, f.argtypes = res, list(args)


_sig(u32, "SetThreadDpiAwarenessContext", wt.HANDLE, wt.HANDLE)
_sig(u32, "SendInput", wt.UINT, wt.UINT, ctypes.POINTER(INPUT), ctypes.c_int)
_sig(u32, "GetDC", wt.HDC, wt.HWND)
_sig(u32, "ReleaseDC", ctypes.c_int, wt.HWND, wt.HDC)
_sig(u32, "EnumDisplayMonitors", wt.BOOL, wt.HDC, ctypes.c_void_p, MONITORENUMPROC, wt.LPARAM)
_sig(u32, "GetMonitorInfoW", wt.BOOL, wt.HMONITOR, ctypes.POINTER(MONITORINFO))
_sig(u32, "GetCursorInfo", wt.BOOL, ctypes.POINTER(CURSORINFO))
_sig(u32, "GetIconInfo", wt.BOOL, wt.HANDLE, ctypes.POINTER(ICONINFO))
_sig(u32, "DrawIconEx", wt.BOOL, wt.HDC, ctypes.c_int, ctypes.c_int, wt.HANDLE, ctypes.c_int, ctypes.c_int, wt.UINT, wt.HANDLE, wt.UINT)
_sig(u32, "SetCursorPos", wt.BOOL, ctypes.c_int, ctypes.c_int)
_sig(u32, "GetCursorPos", wt.BOOL, ctypes.POINTER(wt.POINT))
_sig(u32, "GetForegroundWindow", wt.HWND)
_sig(u32, "SetForegroundWindow", wt.BOOL, wt.HWND)
_sig(u32, "BringWindowToTop", wt.BOOL, wt.HWND)
_sig(u32, "AttachThreadInput", wt.BOOL, wt.DWORD, wt.DWORD, wt.BOOL)
_sig(u32, "GetWindowThreadProcessId", wt.DWORD, wt.HWND, ctypes.POINTER(wt.DWORD))
_sig(u32, "GetKeyboardLayout", wt.HKL, wt.DWORD)
_sig(u32, "VkKeyScanExW", wt.SHORT, wt.WCHAR, wt.HKL)
_sig(u32, "MapVirtualKeyExW", wt.UINT, wt.UINT, wt.UINT, wt.HKL)
_sig(u32, "EnumWindows", wt.BOOL, WNDENUMPROC, wt.LPARAM)
for _n in ("IsWindow", "IsWindowVisible", "IsIconic", "IsZoomed", "DestroyWindow"):
    _sig(u32, _n, wt.BOOL, wt.HWND)
_sig(u32, "GetWindow", wt.HWND, wt.HWND, wt.UINT)
_sig(u32, "GetAncestor", wt.HWND, wt.HWND, wt.UINT)
_sig(u32, "WindowFromPoint", wt.HWND, wt.POINT)
_sig(u32, "GetWindowLongW", wt.LONG, wt.HWND, ctypes.c_int)
_sig(u32, "GetWindowTextW", ctypes.c_int, wt.HWND, wt.LPWSTR, ctypes.c_int)
_sig(u32, "GetClassNameW", ctypes.c_int, wt.HWND, wt.LPWSTR, ctypes.c_int)
_sig(u32, "GetWindowRect", wt.BOOL, wt.HWND, ctypes.POINTER(wt.RECT))
_sig(u32, "ShowWindow", wt.BOOL, wt.HWND, ctypes.c_int)
_sig(u32, "ShowWindowAsync", wt.BOOL, wt.HWND, ctypes.c_int)
_sig(u32, "SetWindowPos", wt.BOOL, wt.HWND, wt.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wt.UINT)
_sig(u32, "PostMessageW", wt.BOOL, wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM)
_sig(u32, "FindWindowW", wt.HWND, wt.LPCWSTR, wt.LPCWSTR)
_sig(u32, "MessageBoxTimeoutW", ctypes.c_int, wt.HWND, wt.LPCWSTR, wt.LPCWSTR, wt.UINT, wt.WORD, wt.DWORD)
_sig(u32, "CreateWindowExW", wt.HWND, wt.DWORD, wt.LPCWSTR, wt.LPCWSTR, wt.DWORD, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
     wt.HWND, wt.HMENU, wt.HINSTANCE, wt.LPVOID)
_sig(u32, "PeekMessageW", wt.BOOL, ctypes.POINTER(wt.MSG), wt.HWND, wt.UINT, wt.UINT, wt.UINT)
_sig(u32, "TranslateMessage", wt.BOOL, ctypes.POINTER(wt.MSG))
_sig(u32, "DispatchMessageW", LRESULT, ctypes.POINTER(wt.MSG))
_sig(u32, "SendMessageW", LRESULT, wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM)
_sig(u32, "OpenInputDesktop", wt.HANDLE, wt.DWORD, wt.BOOL, wt.DWORD)
_sig(u32, "CloseDesktop", wt.BOOL, wt.HANDLE)
_sig(g32, "CreateCompatibleDC", wt.HDC, wt.HDC)
_sig(g32, "CreateCompatibleBitmap", wt.HBITMAP, wt.HDC, ctypes.c_int, ctypes.c_int)
_sig(g32, "SelectObject", wt.HANDLE, wt.HDC, wt.HANDLE)
_sig(g32, "BitBlt", wt.BOOL, wt.HDC, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wt.HDC, ctypes.c_int, ctypes.c_int, wt.DWORD)
_sig(g32, "GetDIBits", ctypes.c_int, wt.HDC, wt.HBITMAP, wt.UINT, wt.UINT, ctypes.c_void_p, ctypes.c_void_p, wt.UINT)
_sig(g32, "DeleteObject", wt.BOOL, wt.HANDLE)
_sig(g32, "DeleteDC", wt.BOOL, wt.HDC)
_sig(g32, "GetStockObject", wt.HANDLE, ctypes.c_int)
_sig(k32, "OpenProcess", wt.HANDLE, wt.DWORD, wt.BOOL, wt.DWORD)
_sig(k32, "CloseHandle", wt.BOOL, wt.HANDLE)
_sig(a32, "OpenProcessToken", wt.BOOL, wt.HANDLE, wt.DWORD, ctypes.POINTER(wt.HANDLE))
_sig(a32, "GetTokenInformation", wt.BOOL, wt.HANDLE, ctypes.c_int, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD))
_sig(wts, "WTSQuerySessionInformationW", wt.BOOL, wt.HANDLE, wt.DWORD, ctypes.c_int, ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(wt.DWORD))
_sig(wts, "WTSFreeMemory", None, ctypes.c_void_p)

DPI_PER_MONITOR_V2 = wt.HANDLE(-4)
WS_EX_TOOLWINDOW, GWL_EXSTYLE, GW_OWNER, GA_ROOT = 0x80, -20, 4, 2
KEYUP, UNICODE, EXTENDED = 0x2, 0x4, 0x1
BUTTONS = {"left": (0x2, 0x4), "right": (0x8, 0x10), "middle": (0x20, 0x40)}

VK = {"ctrl": 0x11, "shift": 0x10, "alt": 0x12, "altgr": 0xA5, "win": 0x5B, "enter": 0x0D, "tab": 0x09, "escape": 0x1B, "space": 0x20,
      "backspace": 0x08, "delete": 0x2E, "insert": 0x2D, "up": 0x26, "down": 0x28, "left": 0x25, "right": 0x27, "home": 0x24, "end": 0x23,
      "pageup": 0x21, "pagedown": 0x22, "printscreen": 0x2C, "capslock": 0x14, "menu": 0x5D, "pause": 0x13, "numlock": 0x90,
      "scrolllock": 0x91, "volumeup": 0xAF, "volumedown": 0xAE, "volumemute": 0xAD, "playpause": 0xB3}
VK.update({f"f{i}": 0x6F + i for i in range(1, 25)})
EXTENDED_VK = {0x2E, 0x2D, 0x26, 0x28, 0x25, 0x27, 0x24, 0x23, 0x21, 0x22, 0x2C, 0x5B, 0x5D, 0x90, 0xA5, 0xAF, 0xAE, 0xAD, 0xB3}


def dpi_aware(fn):
    @functools.wraps(fn)
    def run(*a, **k):
        old = u32.SetThreadDpiAwarenessContext(DPI_PER_MONITOR_V2)
        try:
            return fn(*a, **k)
        finally:
            if old:
                u32.SetThreadDpiAwarenessContext(old)
    return run


def token_elevated(pid: int) -> bool:
    proc = k32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not proc:
        return False
    token = wt.HANDLE()
    try:
        if not a32.OpenProcessToken(proc, 0x8, ctypes.byref(token)):
            return ctypes.get_last_error() == 5  # an elevated program's token cannot be read from a normal one
        value, size = wt.DWORD(), wt.DWORD()
        return bool(a32.GetTokenInformation(token, 20, ctypes.byref(value), 4, ctypes.byref(size)) and value.value)
    finally:
        if token:
            k32.CloseHandle(token)
        k32.CloseHandle(proc)


class WindowsAdapter(PlatformAdapter):
    name = "windows"
    limitations = [
        "UAC prompts, the lock screen and the sign-in screen cannot be seen or controlled.",
        "Windows of programs running as administrator cannot be controlled unless the agent runs as administrator too.",
        "Ctrl+Alt+Del cannot be sent.",
    ]

    def __init__(self):
        self._i_am_elevated = token_elevated(os.getpid())

    # ---------------------------------------------------------------- session

    def unavailable_reason(self):
        sid = wt.DWORD()
        k32.ProcessIdToSessionId(os.getpid(), ctypes.byref(sid))
        if sid.value == 0:
            return "The agent runs as a Windows service, which has no screen. Start it in the signed-in session."
        buf, size = ctypes.c_void_p(), wt.DWORD()
        if wts.WTSQuerySessionInformationW(None, 0xFFFFFFFF, 25, ctypes.byref(buf), ctypes.byref(size)):  # WTSSessionInfoEx
            try:
                # Level, padding, SessionId, SessionState, SessionFlags (0 = locked)
                if size.value >= 20 and ctypes.c_long.from_address(buf.value + 16).value == 0:
                    return "The PC is locked. Someone has to unlock it at the PC first."
            finally:
                wts.WTSFreeMemory(buf)
        return None

    def secure_screen(self) -> bool:
        desk = u32.OpenInputDesktop(0, False, 0x100)  # fails while UAC or the sign-in screen has the input
        if not desk:
            return True
        u32.CloseDesktop(desk)
        return False

    # ---------------------------------------------------------------- screen

    @dpi_aware
    def monitors(self) -> List[Monitor]:
        found = []

        def cb(handle, _dc, _rect, _data):
            info = MONITORINFO(cbSize=ctypes.sizeof(MONITORINFO))
            if u32.GetMonitorInfoW(handle, ctypes.byref(info)):
                r = info.rcMonitor
                found.append((not info.dwFlags & 1, r.left, r.top, r.right - r.left, r.bottom - r.top))
            return True

        u32.EnumDisplayMonitors(None, None, MONITORENUMPROC(cb), 0)
        # the primary first, then left to right
        return [Monitor(i, x, y, w, h, not secondary) for i, (secondary, x, y, w, h) in enumerate(sorted(found))]

    @dpi_aware
    def grab(self, monitor: Monitor):
        w, h = monitor.width, monitor.height
        screen = u32.GetDC(None)
        if not screen:
            raise RemoteError("capture_failed", "Windows did not allow capturing the screen.")
        mem = g32.CreateCompatibleDC(screen)
        bmp = g32.CreateCompatibleBitmap(screen, w, h)
        old = g32.SelectObject(mem, bmp)
        try:
            if not g32.BitBlt(mem, 0, 0, w, h, screen, monitor.x, monitor.y, 0x00CC0020):
                raise RemoteError("secure_screen", "Windows is showing a protected screen.")
            self._draw_cursor(mem, monitor)
            g32.SelectObject(mem, old)  # GetDIBits wants the bitmap out of the DC
            info = BITMAPINFOHEADER(ctypes.sizeof(BITMAPINFOHEADER), w, -h, 1, 32)
            buf = ctypes.create_string_buffer(w * h * 4)
            if not g32.GetDIBits(screen, bmp, 0, h, buf, ctypes.byref(info), 0):
                raise RemoteError("capture_failed", "The screen could not be read.")
            return buf.raw, w, h
        finally:
            g32.SelectObject(mem, old)
            g32.DeleteObject(bmp)
            g32.DeleteDC(mem)
            u32.ReleaseDC(None, screen)

    @staticmethod
    def _draw_cursor(dc, monitor: Monitor) -> None:
        ci = CURSORINFO(cbSize=ctypes.sizeof(CURSORINFO))
        if not u32.GetCursorInfo(ctypes.byref(ci)) or not ci.flags & 1:
            return
        ii = ICONINFO()
        if not u32.GetIconInfo(ci.hCursor, ctypes.byref(ii)):
            return
        u32.DrawIconEx(dc, ci.pt.x - monitor.x - ii.xHotspot, ci.pt.y - monitor.y - ii.yHotspot, ci.hCursor, 0, 0, 0, None, 3)
        for bmp in (ii.hbmMask, ii.hbmColor):
            if bmp:
                g32.DeleteObject(bmp)

    @dpi_aware
    def cursor(self):
        p = wt.POINT()
        u32.GetCursorPos(ctypes.byref(p))
        return p.x, p.y

    # ---------------------------------------------------------------- input

    @staticmethod
    def _send(*events: INPUT) -> None:
        arr = (INPUT * len(events))(*events)
        if u32.SendInput(len(events), arr, ctypes.sizeof(INPUT)) != len(events):
            raise RemoteError("input_blocked", "Windows refused the input (a protected screen or an administrator window is in front).")

    @staticmethod
    def _mouse(flags: int, data: int = 0) -> INPUT:
        return INPUT(0, INPUT._U(mi=MOUSEINPUT(0, 0, data & 0xFFFFFFFF, flags, 0, 0)))

    def _check_reachable(self, hwnd) -> None:
        # Windows silently drops input aimed at a program with more rights (UIPI), so say it instead
        if self._i_am_elevated or not hwnd:
            return
        pid = wt.DWORD()
        u32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value and token_elevated(pid.value):
            raise RemoteError("elevated_window", "That window runs as administrator, so Windows does not let NeuroDesk control it.")

    @dpi_aware
    def move(self, x: int, y: int) -> None:
        if not u32.SetCursorPos(x, y):
            raise RemoteError("input_blocked", "Windows refused to move the pointer (a protected screen is showing).")

    @dpi_aware
    def button(self, button: str, down: bool) -> None:
        if down:
            p = wt.POINT()
            u32.GetCursorPos(ctypes.byref(p))
            self._check_reachable(u32.WindowFromPoint(p))
        self._send(self._mouse(BUTTONS[button][0 if down else 1]))

    def wheel(self, vertical: int, horizontal: int) -> None:
        events = []
        if vertical:
            events.append(self._mouse(0x0800, vertical))
        if horizontal:
            events.append(self._mouse(0x1000, horizontal))
        if events:
            self._send(*events)

    @staticmethod
    def _layout():
        fg = u32.GetForegroundWindow()
        return u32.GetKeyboardLayout(u32.GetWindowThreadProcessId(fg, None) if fg else 0)

    def virtual_keys(self, key: str) -> List[int]:
        """The keys to hold for `key` on the keyboard layout of the window in front."""
        if key in VK:
            return [VK[key]]
        if len(key) != 1:
            raise RemoteError("bad_key", f"Unknown key '{key}'.")
        scan = u32.VkKeyScanExW(key.lower(), self._layout())
        if scan != -1:
            shift = scan >> 8
            return [VK[n] for bit, n in ((1, "shift"), (2, "ctrl"), (4, "alt")) if shift & bit] + [scan & 0xFF]
        if key.isascii() and key.isalnum():
            return [ord(key.upper())]  # Ctrl+C has to work on a Russian or Urdu layout too
        raise RemoteError("bad_key", f"'{key}' is not on the PC's keyboard layout. Send it as text.")

    def _key_event(self, vk: int, down: bool) -> INPUT:
        scan = u32.MapVirtualKeyExW(vk, 0, self._layout())
        flags = (0 if down else KEYUP) | (EXTENDED if vk in EXTENDED_VK else 0)
        return INPUT(1, INPUT._U(ki=KEYBDINPUT(vk, scan, flags, 0, 0)))

    def key(self, key: str, down: bool) -> None:
        vks = self.virtual_keys(key)
        if down:
            self._check_reachable(u32.GetForegroundWindow())
        self._send(*[self._key_event(vk, down) for vk in (vks if down else vks[::-1])])

    def combo(self, keys: List[str]) -> None:
        # resolved first: an unknown key must not leave the ones before it held down
        vks = list(dict.fromkeys(vk for k in keys for vk in self.virtual_keys(k)))
        self._check_reachable(u32.GetForegroundWindow())
        try:
            for vk in vks:
                self._send(self._key_event(vk, True))
                time.sleep(0.008)
        finally:
            for vk in reversed(vks):
                self._send(self._key_event(vk, False))

    def type_text(self, text: str) -> None:
        self._check_reachable(u32.GetForegroundWindow())
        for ch in text.replace("\r\n", "\n"):
            if ch in "\r\n\t":
                vk = VK["tab" if ch == "\t" else "enter"]
                self._send(self._key_event(vk, True), self._key_event(vk, False))
            else:
                raw = ch.encode("utf-16-le")
                units = [raw[i] | raw[i + 1] << 8 for i in range(0, len(raw), 2)]
                self._send(*[INPUT(1, INPUT._U(ki=KEYBDINPUT(0, c, UNICODE | up, 0, 0))) for up in (0, KEYUP) for c in units])
            time.sleep(0.004)  # some editors drop or reorder characters that arrive in one burst

    def double_click_seconds(self) -> float:
        return u32.GetDoubleClickTime() / 1000.0

    # ---------------------------------------------------------------- windows

    @staticmethod
    def _info(hwnd, active=None) -> WindowInfo:
        if not hwnd:
            return WindowInfo()
        title, cls = ctypes.create_unicode_buffer(256), ctypes.create_unicode_buffer(128)
        u32.GetWindowTextW(hwnd, title, 256)
        u32.GetClassNameW(hwnd, cls, 128)
        pid = wt.DWORD()
        u32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        process = ""
        if psutil is not None and pid.value:
            try:
                process = psutil.Process(pid.value).name().lower()
            except psutil.Error:
                pass
        state = "minimized" if u32.IsIconic(hwnd) else "maximized" if u32.IsZoomed(hwnd) else "normal"
        active = active if active is not None else u32.GetForegroundWindow()
        return WindowInfo(int(hwnd), title.value, process, cls.value, state, int(hwnd) == int(active or 0))

    def active_window(self) -> WindowInfo:
        return self._info(u32.GetForegroundWindow())

    @dpi_aware
    def window_at(self, x: int, y: int) -> WindowInfo:
        hwnd = u32.WindowFromPoint(wt.POINT(x, y))
        return self._info(u32.GetAncestor(hwnd, GA_ROOT) if hwnd else None)

    def windows(self) -> List[WindowInfo]:
        from agent.services import app_inventory
        return [self._info(w["hwnd"]) for w in app_inventory.app_windows()]

    @dpi_aware
    def window_action(self, window_id: int, action: str, width=None, height=None, monitor=None) -> dict:
        hwnd = wt.HWND(window_id)
        if not u32.IsWindow(hwnd) or not u32.IsWindowVisible(hwnd):
            raise RemoteError("no_window", "That window is not open any more.")
        self._check_reachable(hwnd)
        if action == "minimize":
            u32.ShowWindowAsync(hwnd, 6)
            done = lambda: bool(u32.IsIconic(hwnd))
        elif action == "maximize":
            self._to_front(hwnd)
            u32.ShowWindowAsync(hwnd, 3)
            done = lambda: bool(u32.IsZoomed(hwnd))
        elif action == "restore":
            u32.ShowWindowAsync(hwnd, 9)
            done = lambda: not u32.IsIconic(hwnd)
        elif action == "focus":
            self._to_front(hwnd)
            done = lambda: int(u32.GetForegroundWindow() or 0) == window_id
        elif action == "close":
            u32.PostMessageW(hwnd, 0x10, 0, 0)  # the app's own close: it can still ask to save
            done = lambda: not u32.IsWindow(hwnd) or not u32.IsWindowVisible(hwnd)
        elif action in ("resize", "move"):
            mons = self.monitors()
            r = wt.RECT()
            if u32.IsIconic(hwnd) or u32.IsZoomed(hwnd):
                u32.ShowWindow(hwnd, 9)
            u32.GetWindowRect(hwnd, ctypes.byref(r))
            x, y, w, h = r.left, r.top, r.right - r.left, r.bottom - r.top
            if action == "move":
                if monitor is None or not 0 <= monitor < len(mons):
                    raise RemoteError("bad_args", "That monitor does not exist.")
                m = mons[monitor]
                w, h = min(w, m.width), min(h, m.height)
                x, y = m.x + (m.width - w) // 2, m.y + (m.height - h) // 2
            else:
                m = next((m for m in mons if m.x <= x + w // 2 < m.x + m.width and m.y <= y + h // 2 < m.y + m.height), mons[0])
                w, h = round(m.width * width), round(m.height * height)
                x, y = m.x + (m.width - w) // 2, m.y + (m.height - h) // 2
            if not u32.SetWindowPos(hwnd, None, x, y, w, h, 0x4 | 0x10):
                raise RemoteError("not_applied", "Windows did not resize that window.")
            return {"verified": True}
        else:
            raise RemoteError("bad_args", "Unknown window action.")
        end = time.monotonic() + (3 if action == "close" else 1.5)
        while time.monotonic() < end:
            if done():
                return {"verified": True}
            time.sleep(0.1)
        if action == "close":
            return {"verified": False, "message": "The app is still open. It may be asking to save: look at the screen."}
        raise RemoteError("not_applied", "Windows did not apply that to the window.")

    @staticmethod
    def _to_front(hwnd) -> None:
        if u32.IsIconic(hwnd):
            u32.ShowWindow(hwnd, 9)
        me = k32.GetCurrentThreadId()
        fg = u32.GetForegroundWindow()
        other = u32.GetWindowThreadProcessId(fg, None) if fg else 0
        attached = bool(other and other != me and u32.AttachThreadInput(me, other, True))
        try:
            u32.BringWindowToTop(hwnd)
            if not u32.SetForegroundWindow(hwnd):
                u32.keybd_event(0x12, 0, 0, 0)  # an Alt tap lifts the foreground lock
                u32.keybd_event(0x12, 0, 2, 0)
                u32.SetForegroundWindow(hwnd)
        finally:
            if attached:
                u32.AttachThreadInput(me, other, False)

    # ---------------------------------------------------------------- applications

    def applications(self) -> List[dict]:
        from agent.services import app_inventory
        apps = app_inventory._cached()
        return [{"id": a["app_id"], "name": a["name"]} for a in apps if a.get("launch")]

    def launch(self, app_id: str) -> dict:
        from agent.services import app_inventory
        try:
            res = app_inventory.launch(app_id, wait_s=10)
        except app_inventory.AppError as exc:
            raise RemoteError(exc.code, exc.message)
        if res.get("already_running"):
            wins = [w for g in res.get("running") or [] for w in g.get("windows", [])]
            if wins:
                self.window_action(wins[0]["hwnd"], "focus")
        return {"name": (res.get("app") or {}).get("name"), "verified": bool(res.get("verified")), "message": res.get("message")}

    def open_url(self, url: str) -> None:
        from agent.services import window_front

        window_front.follow({"agent_type": "browser_open"})  # or the browser opens behind the window in use
        if not webbrowser.open(url):
            raise RemoteError("launch_failed", "The PC has no browser set to open web pages.")

    # ---------------------------------------------------------------- the person at the PC

    def ask(self, title: str, text: str, timeout: int) -> bool:
        # Yes/No, warning, default No, system modal, in front, on top. 6 = Yes; 32000 = nobody answered
        flags = 0x4 | 0x30 | 0x100 | 0x1000 | 0x10000 | 0x40000
        return u32.MessageBoxTimeoutW(None, text, title, flags, 0, timeout * 1000) == 6

    def dismiss_question(self, title: str) -> None:
        hwnd = u32.FindWindowW(None, title)
        if hwnd:
            u32.PostMessageW(hwnd, 0x111, 7, 0)  # "No"

    def show_indicator(self, text, on_stop, on_lost):
        ready, closing = threading.Event(), threading.Event()
        created = []

        @dpi_aware
        def run():
            screen = self.monitors()[0]
            w, h = min(720, screen.width), 34
            # topmost, not in the taskbar, never takes the focus
            hwnd = u32.CreateWindowExW(0x8 | WS_EX_TOOLWINDOW | 0x08000000, "BUTTON", text, 0x90000000,
                                       screen.x + (screen.width - w) // 2, screen.y, w, h, None, None, None, None)
            if hwnd:
                created.append(hwnd)
                u32.SendMessageW(hwnd, 0x30, g32.GetStockObject(17) or 0, 1)  # the normal UI font
            ready.set()
            if not hwnd:
                return
            msg, raised = wt.MSG(), 0.0
            while not closing.is_set():
                while u32.PeekMessageW(ctypes.byref(msg), None, 0, 0, 1):
                    if msg.message == 0x202:  # left button released on the banner
                        on_stop()
                    u32.TranslateMessage(ctypes.byref(msg))
                    u32.DispatchMessageW(ctypes.byref(msg))
                if not u32.IsWindow(hwnd):
                    on_lost()  # no banner, no remote access
                    return
                if time.monotonic() - raised > 1:
                    raised = time.monotonic()
                    u32.SetWindowPos(hwnd, wt.HWND(-1), 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x40)  # shown and on top, whatever covered it
                closing.wait(0.05)
            u32.DestroyWindow(hwnd)

        t = threading.Thread(target=run, daemon=True)
        t.start()
        ready.wait(5)
        if not created:
            closing.set()
            raise RemoteError("no_indicator", "The remote-access banner could not be shown, so the session was refused.")

        def hide():
            closing.set()
            if t is not threading.current_thread():
                t.join(2)
        return hide
