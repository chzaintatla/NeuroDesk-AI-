"""The mouse, in the coordinates of the monitor being shown (0..1)."""
import time
from typing import Callable, Optional

from agent.remote.platform_adapter import Monitor, PlatformAdapter


class MouseController:
    def __init__(self, adapter: PlatformAdapter, monitor: Callable[[], Monitor]):
        self._os, self._monitor = adapter, monitor
        self.held: set = set()
        self._last_click = 0.0

    def target(self, x: Optional[float] = None, y: Optional[float] = None):
        """The desktop pixel an event is aimed at: the given point, else where the pointer is."""
        if x is not None and y is not None:
            return self._monitor().point(x, y)
        return self._os.cursor()

    def move(self, x=None, y=None, dx=None, dy=None) -> None:
        mon = self._monitor()
        if x is not None and y is not None:
            px, py = mon.point(x, y)
        else:
            cx, cy = self._os.cursor()
            px, py = mon.clamp(cx + round((dx or 0) * mon.width), cy + round((dy or 0) * mon.height))
        self._os.move(px, py)

    def _aim(self, x, y) -> None:
        if x is not None and y is not None:
            self._os.move(*self._monitor().point(x, y))
            time.sleep(0.012)  # let the window under the pointer see it arrive

    def _press(self, button: str) -> None:
        self._os.button(button, True)
        try:
            time.sleep(0.02)
        finally:
            self._os.button(button, False)

    def click(self, x=None, y=None, button: str = "left") -> None:
        self._aim(x, y)
        self._press(button)
        self._last_click = time.monotonic()

    def double_click(self, x=None, y=None, after_click: bool = False) -> None:
        """after_click: the phone already sent the first click (so a single tap never waits for a possible second one). One more
        click makes the double-click, unless the network made it too late for the OS to pair them; then both are sent."""
        self._aim(x, y)
        paired = after_click and time.monotonic() - self._last_click < self._os.double_click_seconds() * 0.8
        if not paired:
            self._press("left")
            time.sleep(0.04)
        self._press("left")
        self._last_click = 0.0

    def down(self, x=None, y=None, button: str = "left") -> None:
        if button in self.held:
            return
        self._aim(x, y)
        self._os.button(button, True)
        self.held.add(button)

    def up(self, x=None, y=None, button: str = "left") -> None:
        self._aim(x, y)
        if button in self.held:
            self._os.button(button, False)
            self.held.discard(button)

    def scroll(self, dx: int = 0, dy: int = 0, x=None, y=None) -> None:
        self._aim(x, y)
        self._os.wheel(dy, dx)

    def drag(self, x: float, y: float, to_x: float, to_y: float, button: str = "left") -> None:
        self.down(x, y, button)
        try:
            for i in range(1, 11):
                self.move(x + (to_x - x) * i / 10, y + (to_y - y) * i / 10)
                time.sleep(0.015)
        finally:
            self.up(button=button)

    def release_all(self) -> None:
        for b in list(self.held):
            try:
                self._os.button(b, False)
            except Exception:
                pass  # e.g. UAC is showing; the OS lets go of buttons by itself then
            self.held.discard(b)
