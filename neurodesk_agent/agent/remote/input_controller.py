"""Turns a checked input event into mouse and keyboard calls. Runs on the session's single input thread, so order is kept."""
from typing import Callable

from agent.remote.keyboard_controller import KeyboardController
from agent.remote.mouse_controller import MouseController
from agent.remote.platform_adapter import Monitor, PlatformAdapter, RemoteError, WindowInfo

POINTER_EVENTS = {"mouse_move", "mouse_click", "mouse_double_click", "mouse_right_click", "mouse_down", "mouse_up", "mouse_drag", "mouse_scroll"}
KEY_EVENTS = {"keyboard_type", "keyboard_press", "keyboard_shortcut", "key_down", "key_up"}
INPUT_EVENTS = POINTER_EVENTS | KEY_EVENTS


class InputController:
    def __init__(self, adapter: PlatformAdapter, monitor: Callable[[], Monitor]):
        self._os = adapter
        self.mouse = MouseController(adapter, monitor)
        self.keyboard = KeyboardController(adapter)

    def target_window(self, kind: str, e: dict) -> WindowInfo:
        """The window an event would land in: under the pointer for the mouse, in front for the keyboard."""
        if kind in POINTER_EVENTS:
            return self._os.window_at(*self.mouse.target(e.get("x"), e.get("y")))
        return self._os.active_window()

    def apply(self, kind: str, e: dict) -> None:
        m, k = self.mouse, self.keyboard
        x, y, button = e.get("x"), e.get("y"), e.get("button", "left")
        if kind == "mouse_move":
            m.move(x, y, e.get("dx"), e.get("dy"))
        elif kind == "mouse_click":
            m.click(x, y, button)
        elif kind == "mouse_right_click":
            m.click(x, y, "right")
        elif kind == "mouse_double_click":
            m.double_click(x, y, bool(e.get("after_click")))
        elif kind == "mouse_down":
            m.down(x, y, button)
        elif kind == "mouse_up":
            m.up(x, y, button)
        elif kind == "mouse_drag":
            m.drag(x, y, e["to_x"], e["to_y"], button)
        elif kind == "mouse_scroll":
            m.scroll(e.get("dx", 0), e.get("dy", 0), x, y)
        elif kind == "keyboard_type":
            k.type(e["text"])
        elif kind == "keyboard_press":
            k.press(e["key"])
        elif kind == "keyboard_shortcut":
            k.shortcut(e["keys"])
        elif kind == "key_down":
            k.down(e["key"])
        elif kind == "key_up":
            k.up(e["key"])
        else:
            raise RemoteError("unknown_event", f"Unknown input '{kind}'.")

    def release_all(self) -> None:
        self.mouse.release_all()
        self.keyboard.release_all()
