"""The AI's eyes and pointer for an app whose controls Windows cannot list (Photoshop, games, Electron apps, canvases).

It sees one picture of that one window, never the whole desktop, and names a point in it. Before acting the agent checks that
the same window is in front, that it has not moved or changed size, that the point really belongs to it, that no password box
is the target, and asks for a confirmation where the control there, or the place itself (terminal, admin tool, payment page),
is risky."""
import base64
import io
import re
import time

from agent.remote import security
from agent.remote.control_lock import control
from agent.remote.keyboard_controller import combination
from agent.remote.platform_adapter import RemoteError, get_adapter
from agent.services.app_inventory import AppError

RISKY = re.compile(r"\b(send|submit|post|publish|delete|remove|erase|discard|pay|purchase|buy|order|checkout|confirm|sign out|log out|"
                   r"uninstall|format|transfer|share|reset|install|accept|agree|allow|grant|empty)\b", re.I)
SAFE_KEYS = {"tab", "escape", "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "backspace", "space"}
SAFE_COMBOS = {"ctrl+a", "ctrl+c", "ctrl+z", "ctrl+y", "ctrl+f", "ctrl+n", "ctrl+t", "ctrl+l"}
_last = {}  # window -> its rectangle in the picture the AI was given


def _window(hwnd: int, name: str = "") -> tuple:
    from agent.services import desktop_control
    hits = desktop_control.find_windows(name, hwnd)
    if not hits:
        raise AppError("not_open", f"{name or 'That window'} is not open.")
    return hits[0]["hwnd"], hits[0].get("title", "")


def _rect(hwnd: int):
    import ctypes.wintypes as wt
    from ctypes import byref
    from agent.remote import windows_adapter as w
    old = w.u32.SetThreadDpiAwarenessContext(w.DPI_PER_MONITOR_V2)
    try:
        r = wt.RECT()
        if not w.u32.GetWindowRect(hwnd, byref(r)):
            raise AppError("no_window", "That window is not open any more.")
        return r.left, r.top, r.right, r.bottom
    finally:
        if old:
            w.u32.SetThreadDpiAwarenessContext(old)


def see(hwnd: int = 0, name: str = "") -> dict:
    """A JPEG of the app's window, as it is on screen."""
    from PIL import Image
    adapter = get_adapter()
    hwnd, title = _window(hwnd, name)
    try:
        with control.ai_input(f"Look at {title or name}"):
            adapter.window_action(hwnd, "focus")
            time.sleep(0.35)
            if adapter.active_window().id != hwnd:
                raise AppError("no_focus", "The window would not come to the front, so it was not captured.")
            rect = _rect(hwnd)
            mx, my = (rect[0] + rect[2]) // 2, (rect[1] + rect[3]) // 2
            monitors = adapter.monitors()
            mon = next((m for m in monitors if m.x <= mx < m.x + m.width and m.y <= my < m.y + m.height), monitors[0])
            data, w, h = adapter.grab(mon)
    except RemoteError as exc:
        raise AppError(exc.code, exc.message)
    box = (max(0, rect[0] - mon.x), max(0, rect[1] - mon.y), min(w, rect[2] - mon.x), min(h, rect[3] - mon.y))
    if box[2] - box[0] < 8 or box[3] - box[1] < 8:
        raise AppError("no_window", "That window is not on the screen.")
    img = Image.frombuffer("RGBA", (w, h), data, "raw", "BGRA", 0, 1).convert("RGB").crop(box)
    img.thumbnail((1280, 1280))
    out = io.BytesIO()
    img.save(out, "JPEG", quality=70)
    _last.clear()  # only the newest picture can be acted on
    _last[hwnd] = (rect, (box[0] + mon.x, box[1] + mon.y, box[2] + mon.x, box[3] + mon.y))
    return {"ok": True, "hwnd": hwnd, "title": title, "image_base64": base64.b64encode(out.getvalue()).decode("ascii")}


def _element(point=None) -> tuple:
    """(name, is a password box) of the control at the point, or of the focused one."""
    try:
        from pywinauto.uia_defines import IUIA
        iuia = IUIA().iuia
        if point:
            import ctypes.wintypes as wt
            el = iuia.ElementFromPoint(wt.POINT(*point))
        else:
            el = iuia.GetFocusedElement()
        return str(el.CurrentName or ""), bool(el.CurrentIsPassword)
    except Exception:
        return "", False


def act(hwnd: int, action: str, x=None, y=None, text: str = "", key: str = "", delta: int = 0, confirmed: bool = False) -> dict:
    """click | double_click | right_click | scroll | type | key, in the window last seen."""
    seen = _last.get(hwnd)
    if not seen:
        raise AppError("stale", "Look at the window again before acting.")
    adapter = get_adapter()
    rect, (left, top, right, bottom) = seen
    point = None
    if action in ("click", "double_click", "right_click", "scroll"):
        if not all(isinstance(v, (int, float)) and 0 <= v <= 1 for v in (x, y)):
            raise AppError("bad_args", "The point must be inside the picture (0 to 1).")
        point = (left + round(x * (right - left - 1)), top + round(y * (bottom - top - 1)))
    elif action == "type":
        if not text or len(text) > 500:
            raise AppError("bad_args", "Text must be 1 to 500 characters.")
    elif action != "key":
        raise AppError("bad_args", "Unknown action.")
    try:
        keys = combination(key.split("+")) if action == "key" else []
        label, password = _element(point)
        if password and action in ("type", "key"):
            raise AppError("sensitive_field", "NeuroDesk does not type into password boxes.")
        if not confirmed:
            window = adapter.active_window()
            if action == "type":
                why = security.risk("keyboard_type", {"text": text}, window) or ("a line break can send it" if "\n" in text or "\r" in text else None)
            elif action == "key":
                why = security.risk("keyboard_shortcut", {"keys": keys}, window)
                if not why and not (set(keys) <= SAFE_KEYS or "+".join(keys) in SAFE_COMBOS):
                    why = f"it would press {'+'.join(keys)}"
            elif action == "scroll":
                why = None
            else:
                why = security.risk("mouse_right_click" if action == "right_click" else "mouse_click", {}, adapter.window_at(*point))
                if not why and RISKY.search(label):
                    why = f'it would click "{label[:80]}"'
            if why:
                return {"ok": False, "code": "needs_confirm", "error": why}
        with control.ai_input(f"{action.replace('_', ' ')} {label}".strip()):
            if adapter.active_window().id != hwnd or _rect(hwnd) != rect:
                return {"ok": False, "code": "window_changed", "error": "The window moved or lost the focus, so nothing was sent."}
            if point and adapter.window_at(*point).id != hwnd:
                return {"ok": False, "code": "covered", "error": "Something else covers that point, so nothing was sent."}
            if action == "type":
                adapter.type_text(text)
            elif action == "key":
                adapter.combo(keys)
            else:
                adapter.move(*point)
                time.sleep(0.03)
                if action == "scroll":
                    adapter.wheel(max(-1200, min(1200, int(delta or -360))), 0)
                else:
                    button = "right" if action == "right_click" else "left"
                    for _ in range(2 if action == "double_click" else 1):
                        adapter.button(button, True)
                        time.sleep(0.025)
                        adapter.button(button, False)
                        time.sleep(0.04)
    except RemoteError as exc:
        raise AppError(exc.code, exc.message)
    time.sleep(0.6)
    return {"ok": True, "action": action, "label": label[:80]}
