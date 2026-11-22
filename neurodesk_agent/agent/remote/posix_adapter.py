"""macOS and Linux (X11). EXPERIMENTAL: written against each system's own tools and not run on either OS.

macOS   pyautogui + osascript. Needs Screen Recording and Accessibility permission for the Python that runs the agent.
Linux   X11 only (not Wayland): pyautogui + xdotool, wmctrl, notify-send, zenity.

A missing tool or permission fails closed: no session starts without a question that was really shown and answered Yes."""
import os
import shutil
import subprocess
import threading
import webbrowser
from pathlib import Path
from typing import List

from agent.remote.platform_adapter import Monitor, PlatformAdapter, RemoteError, WindowInfo


def _run(*args, timeout: float = 10, check: bool = True) -> str:
    try:
        res = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RemoteError("os_tool_failed", f"{args[0]} could not be run: {exc}")
    if check and res.returncode != 0:
        raise RemoteError("os_tool_failed", f"{args[0]} failed: {res.stderr.strip()[:200]}")
    return res.stdout.strip()


class _PosixAdapter(PlatformAdapter):
    _keys = {"escape": "esc", "printscreen": "printscreen", "altgr": "altright", "menu": "apps"}

    @property
    def _gui(self):
        try:
            import pyautogui
        except Exception as exc:
            raise RemoteError("unsupported", f"Mouse and keyboard control is not available: {exc}")
        pyautogui.FAILSAFE = False  # a corner is a normal place to point at remotely
        pyautogui.PAUSE = 0
        return pyautogui

    def monitors(self) -> List[Monitor]:
        w, h = self._gui.size()
        return [Monitor(0, 0, 0, w, h, True)]

    def grab(self, monitor: Monitor):
        from PIL import ImageGrab
        try:
            img = ImageGrab.grab().convert("RGBA")
        except OSError as exc:
            raise RemoteError("capture_failed", f"The screen could not be captured: {exc}")
        return img.tobytes("raw", "BGRA"), img.width, img.height

    def cursor(self):
        return tuple(self._gui.position())

    def move(self, x, y):
        self._gui.moveTo(x, y)

    def button(self, button, down):
        (self._gui.mouseDown if down else self._gui.mouseUp)(button=button)

    def wheel(self, vertical, horizontal):
        def notches(v):
            return int(v / 120) or (1 if v > 0 else -1)
        if vertical:
            self._gui.scroll(notches(vertical))
        if horizontal:
            self._gui.hscroll(notches(horizontal))

    def key(self, key, down):
        (self._gui.keyDown if down else self._gui.keyUp)(self._keys.get(key, key))

    def open_url(self, url):
        if not webbrowser.open(url):
            raise RemoteError("launch_failed", "No browser could be opened.")

    def show_indicator(self, text, on_stop, on_lost):
        self._notify(text)  # must work, or the session is refused
        closed = threading.Event()

        def repeat():
            while not closed.wait(60):
                try:
                    self._notify(text)
                except RemoteError:
                    on_lost()
                    return

        threading.Thread(target=repeat, daemon=True).start()
        return closed.set


class MacAdapter(_PosixAdapter):
    name = "macos"
    limitations = [
        "Experimental: not tested on macOS.",
        "Main display only. Windows are handled per application, not per window.",
        "Screen Recording and Accessibility permission are required. Remote access is shown by a notification that repeats, not a banner.",
    ]
    _keys = {**_PosixAdapter._keys, "win": "command", "alt": "option"}

    @staticmethod
    def _script(source: str, *argv, timeout: float = 10, check: bool = True) -> str:
        # values go in as arguments, never into the script's text
        return _run("osascript", "-e", f"on run argv\n{source}\nend run", *[str(a) for a in argv], timeout=timeout, check=check)

    def unavailable_reason(self):
        return None if shutil.which("osascript") else "osascript is missing."

    def type_text(self, text):
        self._script('tell application "System Events" to keystroke (item 1 of argv)', text)

    def active_window(self):
        try:
            name = self._script('tell application "System Events" to return name of first process whose frontmost is true')
            pid = self._script('tell application "System Events" to return unix id of first process whose frontmost is true')
            return WindowInfo(int(pid), name, name.lower(), active=True)
        except (RemoteError, ValueError):
            return WindowInfo()

    def windows(self):
        rows = self._script('set out to ""\ntell application "System Events"\nrepeat with p in (processes whose background only is false)\n'
                            'set out to out & (unix id of p) & tab & (name of p) & linefeed\nend repeat\nend tell\nreturn out')
        out = []
        for line in rows.splitlines():
            pid, _, name = line.partition("\t")
            if pid.strip().isdigit():
                out.append(WindowInfo(int(pid), name, name.lower()))
        return out

    def window_action(self, window_id, action, **args):
        body = {"focus": "set frontmost of p to true",
                "restore": 'set value of attribute "AXMinimized" of window 1 of p to false',
                "minimize": 'set value of attribute "AXMinimized" of window 1 of p to true',
                "maximize": 'set value of attribute "AXFullScreen" of window 1 of p to true',
                "close": 'click (first button of window 1 of p whose subrole is "AXCloseButton")'}.get(action)
        values = [window_id]
        if action == "resize":
            m = self.monitors()[0]
            body = "set size of window 1 of p to {(item 2 of argv) as integer, (item 3 of argv) as integer}"
            values += [round(m.width * args["width"]), round(m.height * args["height"])]
        if body is None:
            raise RemoteError("unsupported", f"{action} is not supported on macOS.")
        self._script('tell application "System Events"\nset p to first process whose unix id is ((item 1 of argv) as integer)\n'
                     f"{body}\nend tell", *values)
        return {"verified": True}

    def applications(self):
        found = {}
        for root in (Path("/Applications"), Path("/System/Applications"), Path.home() / "Applications"):
            if root.is_dir():
                found.update({str(p): p.stem for p in root.glob("*.app")})
        return [{"id": k, "name": v} for k, v in sorted(found.items(), key=lambda i: i[1].lower())]

    def launch(self, app_id):
        app = next((a for a in self.applications() if a["id"] == app_id), None)
        if app is None:
            raise RemoteError("no_app", "That application is not installed.")
        _run("open", "-a", app["id"])
        return {"name": app["name"], "verified": True}

    def ask(self, title, text, timeout):
        out = self._script('return button returned of (display dialog (item 2 of argv) with title (item 1 of argv) buttons {"No", "Yes"} '
                           f'default button "No" with icon caution giving up after {int(timeout)})', title, text, timeout=timeout + 10, check=False)
        return out == "Yes"

    def _notify(self, text):
        self._script('display notification (item 1 of argv) with title "NeuroDesk"', text)


class LinuxAdapter(_PosixAdapter):
    name = "linux"
    limitations = [
        "Experimental: not tested on Linux.",
        "X11 only; Wayland blocks screen capture and input from other programs.",
        "All monitors appear as one screen. Remote access is shown by a notification that repeats, not a banner.",
    ]
    _keys = {**_PosixAdapter._keys, "win": "winleft"}

    def unavailable_reason(self):
        if not os.environ.get("DISPLAY") or os.environ.get("XDG_SESSION_TYPE") == "wayland":
            return "Remote desktop needs an X11 session."
        missing = [t for t in ("xdotool", "wmctrl", "zenity", "notify-send") if not shutil.which(t)]
        return f"Install {', '.join(missing)} first." if missing else None

    def type_text(self, text):
        _run("xdotool", "type", "--clearmodifiers", "--", text, timeout=60)

    @staticmethod
    def _describe(wid: int, active: bool = False) -> WindowInfo:
        pid = _run("xdotool", "getwindowpid", str(wid), check=False)
        process = ""
        if pid.isdigit():
            try:
                process = Path(f"/proc/{pid}/comm").read_text().strip().lower()
            except OSError:
                pass
        return WindowInfo(wid, _run("xdotool", "getwindowname", str(wid), check=False), process, active=active)

    def active_window(self):
        try:
            return self._describe(int(_run("xdotool", "getactivewindow")), True)
        except (RemoteError, ValueError):
            return WindowInfo()

    def windows(self):
        ids = [line.split()[0] for line in _run("wmctrl", "-l").splitlines() if line.strip()]
        return [self._describe(int(i, 16)) for i in ids]

    def window_action(self, window_id, action, **args):
        wid, hexid = str(window_id), hex(window_id)
        if action in ("focus", "restore"):
            _run("xdotool", "windowactivate", wid)
        elif action == "minimize":
            _run("xdotool", "windowminimize", wid)
        elif action == "maximize":
            _run("wmctrl", "-i", "-r", hexid, "-b", "add,maximized_vert,maximized_horz")
        elif action == "close":
            _run("wmctrl", "-i", "-c", hexid)
        elif action == "resize":
            m = self.monitors()[0]
            _run("xdotool", "windowsize", wid, str(round(m.width * args["width"])), str(round(m.height * args["height"])))
        else:
            raise RemoteError("unsupported", f"{action} is not supported on Linux.")
        return {"verified": True}

    def applications(self):
        found = {}
        for root in (Path("/usr/share/applications"), Path.home() / ".local/share/applications"):
            for f in root.glob("*.desktop") if root.is_dir() else ():
                lines = f.read_text(errors="ignore").splitlines()
                name = next((x[5:] for x in lines if x.startswith("Name=")), None)
                if name and "NoDisplay=true" not in lines:
                    found[f.stem] = name
        return [{"id": k, "name": v} for k, v in sorted(found.items(), key=lambda i: i[1].lower())]

    def launch(self, app_id):
        app = next((a for a in self.applications() if a["id"] == app_id), None)
        if app is None:
            raise RemoteError("no_app", "That application is not installed.")
        subprocess.Popen(["gtk-launch", app["id"]], start_new_session=True)
        return {"name": app["name"], "verified": False}

    def ask(self, title, text, timeout):
        try:
            res = subprocess.run(["zenity", "--question", "--default-cancel", "--no-markup", f"--title={title}", f"--text={text}",
                                  f"--timeout={int(timeout)}"], capture_output=True, timeout=timeout + 10)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return res.returncode == 0

    def _notify(self, text):
        _run("notify-send", "--urgency=critical", "NeuroDesk", text)
