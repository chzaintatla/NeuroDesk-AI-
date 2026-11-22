"""What the remote desktop needs from an operating system. Everything above this file is OS-independent."""
import os
import sys
from abc import ABC, abstractmethod
from dataclasses import asdict, dataclass
from typing import Callable, List, Optional, Tuple


class RemoteError(Exception):
    """A refusal or failure that is shown to the phone as it is."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code, self.message = code, message


@dataclass(frozen=True)
class Monitor:
    index: int
    x: int
    y: int
    width: int
    height: int
    primary: bool = False

    def as_dict(self) -> dict:
        return asdict(self)

    def point(self, x: float, y: float) -> Tuple[int, int]:
        """(0..1, 0..1) of this monitor's picture -> a pixel of the whole desktop (other monitors can be at negative positions)."""
        return (self.x + round(min(1.0, max(0.0, x)) * (self.width - 1)),
                self.y + round(min(1.0, max(0.0, y)) * (self.height - 1)))

    def clamp(self, x: int, y: int) -> Tuple[int, int]:
        return min(self.x + self.width - 1, max(self.x, x)), min(self.y + self.height - 1, max(self.y, y))

    def relative(self, x: int, y: int) -> Tuple[float, float]:
        x, y = self.clamp(x, y)
        return (x - self.x) / max(1, self.width - 1), (y - self.y) / max(1, self.height - 1)


@dataclass(frozen=True)
class WindowInfo:
    id: int = 0
    title: str = ""
    process: str = ""
    cls: str = ""
    state: str = "normal"
    active: bool = False

    def as_dict(self) -> dict:
        return asdict(self)


class PlatformAdapter(ABC):
    """One operating system. A method that the OS cannot do raises RemoteError("unsupported", ...)."""

    name = "unknown"
    limitations: List[str] = []

    # --- session
    @abstractmethod
    def unavailable_reason(self) -> Optional[str]:
        """Why the desktop cannot be shared now (no desktop session, locked, missing tools), or None."""

    def secure_screen(self) -> bool:
        """True while the OS shows a screen that no program may see or control (UAC, sign-in)."""
        return False

    # --- screen
    @abstractmethod
    def monitors(self) -> List[Monitor]: ...

    @abstractmethod
    def grab(self, monitor: Monitor) -> Tuple[bytes, int, int]:
        """BGRA bytes, width, height."""

    @abstractmethod
    def cursor(self) -> Tuple[int, int]: ...

    # --- input
    @abstractmethod
    def move(self, x: int, y: int) -> None: ...

    @abstractmethod
    def button(self, button: str, down: bool) -> None: ...

    @abstractmethod
    def wheel(self, vertical: int, horizontal: int) -> None: ...

    @abstractmethod
    def key(self, key: str, down: bool) -> None: ...

    def combo(self, keys: List[str]) -> None:
        pressed = []
        try:
            for k in keys:
                self.key(k, True)
                pressed.append(k)
        finally:
            for k in reversed(pressed):
                self.key(k, False)

    @abstractmethod
    def type_text(self, text: str) -> None: ...

    def double_click_seconds(self) -> float:
        return 0.5

    # --- windows
    @abstractmethod
    def active_window(self) -> WindowInfo: ...

    def window_at(self, x: int, y: int) -> WindowInfo:
        return self.active_window()

    @abstractmethod
    def windows(self) -> List[WindowInfo]: ...

    @abstractmethod
    def window_action(self, window_id: int, action: str, **args) -> dict: ...

    # --- applications
    @abstractmethod
    def applications(self) -> List[dict]: ...

    @abstractmethod
    def launch(self, app_id: str) -> dict: ...

    @abstractmethod
    def open_url(self, url: str) -> None: ...

    # --- the person at the PC
    @abstractmethod
    def ask(self, title: str, text: str, timeout: int) -> bool:
        """A question on the PC. Only an explicit yes returns True; no answer, a closed box or a failure is no."""

    def dismiss_question(self, title: str) -> None:
        pass

    @abstractmethod
    def show_indicator(self, text: str, on_stop: Callable[[], None], on_lost: Callable[[], None]) -> Callable[[], None]:
        """Shows that remote access is running and returns what hides it. Raises when it cannot be shown."""


_adapter: Optional[PlatformAdapter] = None


def get_adapter() -> PlatformAdapter:
    global _adapter
    if _adapter is None:
        if os.name == "nt":
            from agent.remote.windows_adapter import WindowsAdapter
            _adapter = WindowsAdapter()
        elif sys.platform == "darwin":
            from agent.remote.posix_adapter import MacAdapter
            _adapter = MacAdapter()
        else:
            from agent.remote.posix_adapter import LinuxAdapter
            _adapter = LinuxAdapter()
    return _adapter
