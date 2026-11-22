"""The keyboard: text in any language, keys, combinations, held keys."""
from typing import List

from agent.remote.platform_adapter import PlatformAdapter, RemoteError

ALIASES = {"control": "ctrl", "esc": "escape", "return": "enter", "del": "delete", "cmd": "win", "command": "win", "meta": "win",
           "super": "win", "windows": "win", "option": "alt", "ins": "insert", "pgup": "pageup", "pgdn": "pagedown",
           "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right", " ": "space"}
MODIFIERS = ("ctrl", "alt", "altgr", "shift", "win")
NAMED = set(MODIFIERS) | {"enter", "tab", "escape", "space", "backspace", "delete", "insert", "up", "down", "left", "right", "home", "end",
                          "pageup", "pagedown", "printscreen", "capslock", "menu", "pause", "numlock", "scrolllock",
                          "volumeup", "volumedown", "volumemute", "playpause"} | {f"f{i}" for i in range(1, 25)}


def normalise(key: str) -> str:
    k = key.lower()
    k = ALIASES.get(k, k)
    if k in NAMED or (len(k) == 1 and k.isprintable()):
        return k
    raise RemoteError("bad_key", f"Unknown key '{key[:20]}'.")


def combination(keys: List[str]) -> List[str]:
    """Normalised and without repeats, modifiers first whatever order they came in."""
    out = list(dict.fromkeys(normalise(k) for k in keys))
    return [k for k in out if k in MODIFIERS] + [k for k in out if k not in MODIFIERS]


class KeyboardController:
    def __init__(self, adapter: PlatformAdapter):
        self._os = adapter
        self.held: List[str] = []

    def type(self, text: str) -> None:
        self._os.type_text(text)

    def press(self, key: str) -> None:
        self._os.combo([normalise(key)])

    def shortcut(self, keys: List[str]) -> None:
        self._os.combo(combination(keys))

    def down(self, key: str) -> None:
        k = normalise(key)
        if k not in self.held:
            self._os.key(k, True)
            self.held.append(k)

    def up(self, key: str) -> None:
        k = normalise(key)
        if k in self.held:
            self._os.key(k, False)
            self.held.remove(k)

    def release_all(self) -> None:
        for k in reversed(self.held):
            try:
                self._os.key(k, False)
            except Exception:
                pass
        self.held.clear()
