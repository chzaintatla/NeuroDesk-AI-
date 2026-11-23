"""Phase 10: control desktop apps by name, and drive IDEs (VS Code, Cursor, Antigravity).

Windows and processes are found from what is really open (agent/services/app_inventory.py), never from a path or a
command sent from outside. Closing is the app's own close (it can still ask to save); ending a process is refused for
Windows' own processes and for NeuroDesk itself. IDE keyboard shortcuts live in agent/config/ide_shortcuts.json
(per app and per version, with an override file in %LOCALAPPDATA%\\NeuroDesk) because they change between versions.
"""
import ctypes
import json
import os
import re
import subprocess
import time
from pathlib import Path
from typing import Optional

from agent.remote.control_lock import FocusLost, Stopped, control
from agent.services import app_inventory as ai
from agent.services.app_inventory import AppError

try:
    import psutil
except ImportError:
    psutil = None

_CONFIG = Path(__file__).resolve().parent.parent / "config" / "ide_shortcuts.json"
_OVERRIDE = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk" / "ide_shortcuts.json"

# what people say -> process names (without .exe) and a title word
ALIASES = {
    "vscode": ["code"], "vs code": ["code"], "visual studio code": ["code"], "code": ["code"],
    "cursor": ["cursor"], "antigravity": ["antigravity", "antigravity ide"],
    "chrome": ["chrome"], "google chrome": ["chrome"], "edge": ["msedge"], "microsoft edge": ["msedge"], "firefox": ["firefox"],
    "notepad": ["notepad"], "word": ["winword"], "excel": ["excel"], "powerpoint": ["powerpnt"], "outlook": ["outlook"],
    "whatsapp": ["whatsapp"], "spotify": ["spotify"], "zoom": ["zoom"], "teams": ["ms-teams", "teams"], "discord": ["discord"],
    "calculator": ["calculatorapp", "calc"], "claude": ["claude"], "codex": ["codex"], "chatgpt": ["chatgpt"], "explorer": ["explorer"], "file explorer": ["explorer"],
}
# never ended by NeuroDesk, whoever asks
PROTECTED = {"system", "registry", "smss", "csrss", "wininit", "winlogon", "services", "lsass", "svchost", "dwm", "fontdrvhost", "explorer"}


def _names(name: str) -> list:
    n = re.sub(r"\.exe$", "", (name or "").strip().lower())
    return ALIASES.get(n, [n]) if n else []


def find_windows(name: str = "", hwnd: int = 0, pid: int = 0) -> list:
    """Open windows of an app, best first (the active one, then the others). Matches the process name, else the title."""
    wins = ai.window_list()
    if hwnd:
        return [w for w in wins if w["hwnd"] == hwnd]
    if pid:
        return [w for w in wins if w["pid"] == pid]
    names = _names(name)
    if not names:
        return []
    by_proc = [w for w in wins if re.sub(r"\.exe$", "", w["process"].lower()) in names]
    hits = by_proc or [w for w in wins if any(n in w["title"].lower() for n in names)]
    return sorted(hits, key=lambda w: not w["active"])


def window_op(name: str, action: str, hwnd: int = 0, all_windows: bool = False) -> dict:
    """focus / minimize / maximize / restore / close / snap:<left|right|top|bottom> for an app by name (or a window handle)."""
    hits = find_windows(name, hwnd)
    if not hits:
        return {"ok": False, "code": "not_open", "error": f"{name or 'That window'} is not open."}
    targets = hits if all_windows else hits[:1]
    results = []
    for w in targets:
        control.checkpoint()
        if action.startswith("snap:"):
            results.append(ai.window_snap(w["hwnd"], action.split(":", 1)[1]))
        else:
            results.append(ai.window_action(w["hwnd"], w["pid"], action))
    ok = all(r.get("ok") for r in results)
    out = {"ok": ok, "verified": all(r.get("verified") for r in results), "action": action, "windows": [{"hwnd": w["hwnd"], "title": w["title"]} for w in targets],
           "results": results}
    if len(hits) > len(targets):
        out["other_windows"] = len(hits) - len(targets)
    if not ok:
        out.update({"code": "not_applied", "error": next((r.get("error") for r in results if r.get("error")), "The window did not change.")})
    return out


def kill_app(name: str = "", pid: int = 0) -> dict:
    """End an app's processes (high risk: the server asks the user first). Windows' own processes and NeuroDesk are refused."""
    if psutil is None:
        raise AppError("no_psutil", "Process management is not available.")
    mine = {os.getpid(), os.getppid()}
    if pid:
        procs = [p for p in psutil.process_iter(["pid", "name"]) if p.info["pid"] == pid]
    else:
        names = _names(name)
        if not names:
            raise AppError("bad_args", "Say which app to end.")
        procs = [p for p in psutil.process_iter(["pid", "name"]) if re.sub(r"\.exe$", "", (p.info["name"] or "").lower()) in names]
    if not procs:
        return {"ok": False, "code": "not_open", "error": f"{name or pid} is not running."}
    stems = {re.sub(r"\.exe$", "", (p.info["name"] or "").lower()) for p in procs}
    if stems & PROTECTED:
        raise AppError("protected", "That is part of Windows, so NeuroDesk will not end it.")
    if any(p.info["pid"] in mine or (p.info["name"] or "").lower().startswith(("neurodesk", "python")) for p in procs):
        raise AppError("protected", "NeuroDesk will not end itself or its own helpers.")
    ended = []
    for p in procs:
        try:
            p.kill()
            ended.append(p.info["pid"])
        except psutil.NoSuchProcess:
            ended.append(p.info["pid"])
        except psutil.AccessDenied:
            raise AppError("access_denied", f"Windows refused ending {p.info['name']} (it may need administrator rights).")
    psutil.wait_procs(procs, timeout=3)
    gone = [p.info["pid"] for p in procs if not psutil.pid_exists(p.info["pid"])]
    return {"ok": len(gone) == len(ended), "verified": len(gone) == len(ended), "ended": ended, "name": sorted(stems)[0]}


# ---------------------------------------------------------------- keyboard (a chord such as "ctrl+shift+`" or "ctrl+k s")

_VK = {"ctrl": 0x11, "shift": 0x10, "alt": 0x12, "win": 0x5B, "enter": 0x0D, "tab": 0x09, "esc": 0x1B, "space": 0x20, "backspace": 0x08,
       "delete": 0x2E, "up": 0x26, "down": 0x28, "left": 0x25, "right": 0x27, "home": 0x24, "end": 0x23, "`": 0xC0, "-": 0xBD, "=": 0xBB,
       ",": 0xBC, ".": 0xBE, "/": 0xBF, ";": 0xBA, "'": 0xDE, "[": 0xDB, "]": 0xDD, "\\": 0xDC}
_VK.update({f"f{i}": 0x6F + i for i in range(1, 13)})


def parse_chords(spec: str) -> list:
    """"ctrl+k s" -> [[0x11, 0x4B], [0x53]]: chords separated by spaces, keys by +."""
    chords = []
    for part in (spec or "").lower().split():
        keys = []
        for k in part.split("+"):
            if k in _VK:
                keys.append(_VK[k])
            elif len(k) == 1 and (k.isalnum()):
                keys.append(ord(k.upper()))
            else:
                raise AppError("bad_args", f"Unknown key '{k}' in the shortcut '{spec}'.")
        if keys:
            chords.append(keys)
    return chords


def _same_front():
    """A check, for after a pause, that keys still land in the window they were meant for."""
    u = ctypes.windll.user32
    before = u.GetForegroundWindow()
    return lambda: u.GetForegroundWindow() == before


def send_keys(spec: str) -> None:
    """Keys pressed by the AI: they wait while the user has control."""
    with control.ai_input(front=_same_front()):
        press_keys(spec)


def press_keys(spec: str) -> None:
    user32 = ctypes.windll.user32
    for keys in parse_chords(spec):
        for vk in keys:
            user32.keybd_event(vk, 0, 0, 0)
        for vk in reversed(keys):
            user32.keybd_event(vk, 0, 2, 0)
        time.sleep(0.12)


def paste_text(text: str) -> None:
    """Puts the text on the clipboard (exactly, via a file so no quoting can change it) and pastes it, then restores the old clipboard."""
    tmp = Path(os.environ.get("TEMP") or Path.home()) / "NeuroDesk" / "paste.txt"
    tmp.parent.mkdir(parents=True, exist_ok=True)
    tmp.write_text(text, encoding="utf-8")
    old = subprocess.run(["powershell", "-NoProfile", "-Command", "Get-Clipboard -Raw"], capture_output=True, text=True, timeout=20).stdout
    set_cb = "Set-Clipboard -Value ([IO.File]::ReadAllText('%s', [Text.Encoding]::UTF8))"
    subprocess.run(["powershell", "-NoProfile", "-Command", set_cb % tmp], capture_output=True, timeout=20)
    time.sleep(0.15)
    send_keys("ctrl+v")
    time.sleep(0.3)
    tmp.unlink(missing_ok=True)
    if old:
        subprocess.run(["powershell", "-NoProfile", "-Command", "Set-Clipboard -Value $input"], input=old, capture_output=True, text=True, timeout=20)


# ---------------------------------------------------------------- IDE shortcuts, per app and per version

def load_shortcuts(ide: str, version: str = "") -> dict:
    """The shortcuts for an IDE: the shipped file, an optional per-user override file, then the entry for the installed
    version (the longest matching version prefix) on top."""
    merged = {}
    for src in (_CONFIG, _OVERRIDE):
        try:
            data = json.loads(src.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        entry = (data.get("ides") or {}).get(ide) or {}
        merged.update(entry.get("shortcuts") or {})
        versions = entry.get("versions") or {}
        best = max((v for v in versions if version.startswith(v)), key=len, default=None)
        if best:
            merged.update((versions[best] or {}).get("shortcuts") or {})
    return merged


IDE_PROCESS = {"vscode": "code", "cursor": "cursor", "antigravity": "antigravity"}


def _ide_key(ide: str) -> str:
    n = re.sub(r"[^a-z]", "", (ide or "").lower())
    if "cursor" in n:
        return "cursor"
    if "antigravity" in n:
        return "antigravity"
    if n in ("vscode", "code", "visualstudiocode"):
        return "vscode"
    raise AppError("bad_args", "Choose VS Code, Cursor or Antigravity.")


def ide_command(ide: str, command: str, folder: str = "") -> dict:
    """A named IDE action (new_terminal, save_all, close_folder, command_palette, toggle_chat...) sent as that IDE's own shortcut."""
    key = _ide_key(ide)
    keys = load_shortcuts(key)
    if command not in keys:
        raise AppError("bad_args", f"No shortcut named '{command}' for {key}. Known: {', '.join(sorted(keys))}.")
    wins = find_windows(IDE_PROCESS[key])
    if folder:
        base = Path(folder).name.lower()
        wins = [w for w in wins if base in w["title"].lower()] or wins
    if not wins:
        return {"ok": False, "code": "not_open", "error": f"{key} is not open."}
    r = ai.window_action(wins[0]["hwnd"], wins[0]["pid"], "focus")
    if not r.get("verified"):
        return {"ok": False, "code": "no_focus", "error": "The IDE window would not come to the front, so no keys were sent."}
    send_keys(keys[command])
    return {"ok": True, "ide": key, "command": command, "keys": keys[command], "window": wins[0]["title"]}


def ide_task(ide: str, folder: str, prompt: str) -> dict:
    """Types a task into the IDE's agent chat: focus the window, open the chat panel with its shortcut, paste, Enter. This is the
    UI route (Cursor, Antigravity without its chat command); it cannot see whether the agent finished, so the result says
    "submitted" and the caller compares the project's files afterwards (dev_apps.project_changes)."""
    key = _ide_key(ide)
    if not (prompt or "").strip():
        raise AppError("bad_args", "The task is empty.")
    shortcuts = load_shortcuts(key)
    chat = shortcuts.get("toggle_chat")
    if not chat:
        raise AppError("unsupported", f"No chat shortcut is configured for {key}.")
    opened = ide_command(key, "toggle_chat", folder)
    if not opened.get("ok"):
        return opened
    time.sleep(0.8)
    paste_text(prompt)
    send_keys("enter")
    return {"ok": True, "submitted": True, "ide": key, "route": "ui", "window": opened["window"], "since": time.time(),
            "note": "The task was typed into the IDE's chat. NeuroDesk cannot read its answer; check the project's changes."}


# ---------------------------------------------------------------- generic UI (perception step)

def _value_of(el, limit: int = 160) -> str:
    """The text in an edit box / document, or "" if the control does not say."""
    try:
        v = el.iface_value.CurrentValue
        if v:
            return str(v)[:limit]
    except Exception:
        pass
    try:
        return str(el.iface_text.DocumentRange.GetText(limit) or "")[:limit]
    except Exception:
        return ""


def ui_tree(hwnd: int, limit: int = 120, name: str = "") -> dict:
    """The clickable / typeable controls of a window as a numbered list, for a model to choose from (never raw screen coordinates)."""
    try:
        from pywinauto import Desktop
    except ImportError:
        raise AppError("no_uia", "Windows UI Automation (pywinauto) is not installed with the agent.")
    title = ""
    if not hwnd and name:  # by app name: the best window of that app, brought to the front so its controls are drawn
        hits = find_windows(name)
        if not hits:
            raise AppError("not_open", f"{name} is not open. Open it first.")
        hwnd, title = hits[0]["hwnd"], hits[0].get("title", "")
        window_op(name, "restore" if hits[0].get("state") == "minimized" else "focus", hwnd)
        time.sleep(0.3)
    if not hwnd or not ai._user32.IsWindow(hwnd):
        raise AppError("no_window", "That window is not open any more.")
    root = Desktop(backend="uia").window(handle=hwnd)
    items = []
    for el in root.descendants():
        try:
            info = el.element_info
            kind = info.control_type
            if kind not in ("Button", "Edit", "MenuItem", "TabItem", "CheckBox", "RadioButton", "ComboBox", "Hyperlink", "ListItem", "Document"):
                continue
            name = (info.name or "").strip()
            if not name and kind != "Edit":
                continue
            r = info.rectangle
            if r.width() <= 0 or r.height() <= 0 or not info.visible:
                continue
            item = {"id": len(items) + 1, "type": kind, "name": name[:80], "enabled": bool(info.enabled), "auto_id": info.automation_id or ""}
            if kind in ("Edit", "Document", "ComboBox") and not getattr(info, "password", False):
                shown = _value_of(el)  # what a text box holds: how a model can see that typing worked (never a password box)
                if shown:
                    item["value"] = shown
            items.append(item)
            _UI_CACHE[(hwnd, len(items))] = el
            if len(items) >= limit:
                break
        except Exception:
            continue
    return {"ok": True, "hwnd": hwnd, "title": title or ai._title(hwnd), "elements": items, "truncated": len(items) >= limit,
            "readouts": _readouts(root)}


def _readouts(root) -> list:
    """Read-only text an app shows as its answer (a calculator's "Display is 25", a "Result: …" label). These are not
    controls to click, so they are kept apart from the element list."""
    out = []
    try:
        for el in root.descendants(control_type="Text"):
            info = el.element_info
            text = (info.name or "").strip()
            if not text:
                continue
            if info.automation_id in ("CalculatorResults", "CalculatorExpression") or re.match(r"^(display|result|answer|total|output)\b", text, re.I):
                out.append(text[:120])
            if len(out) >= 4:
                break
    except Exception:
        pass
    return out


_UI_CACHE: dict = {}


def ui_act(hwnd: int, element_id: int, action: str, text: str = "") -> dict:
    """click / type / focus on an element from the last ui_tree of that window. Typing never goes into a password box."""
    el = _UI_CACHE.get((hwnd, element_id))
    if el is None:
        raise AppError("stale", "Read the window's controls again (ui_tree) before acting.")
    try:
        if el.element_info.control_type == "Edit" and getattr(el.element_info, "password", False):
            raise AppError("sensitive_field", "NeuroDesk does not type into password boxes.")
        control.checkpoint()
        control.note(f"{action} {el.element_info.name or el.element_info.control_type}")
        if action == "click":
            if hasattr(el, "invoke") and el.element_info.control_type in ("Button", "MenuItem", "Hyperlink"):
                el.invoke()  # not under the input lock: it can block until a dialog it opened is closed
            else:
                with control.ai_input():
                    el.click_input()
        elif action == "type":
            # pasted, not typed key by key: key-by-key input lost and reordered letters in some editors ("world" arrived as "wdlro"), and it
            # cannot carry Urdu or other non-Latin text at all
            if len(text) > 2000:
                raise AppError("bad_args", "At most 2000 characters at a time.")
            from agent.services.remote_view import _bring_to_front
            if not _bring_to_front(hwnd):  # a paste goes to whatever has the focus: never paste unless the target window really is in front
                return {"ok": False, "code": "no_focus", "error": "Windows would not bring that window to the front, so nothing was typed."}
            el.set_focus()
            try:
                with control.ai_input():
                    el.click_input()  # puts the caret in the field
            except (Stopped, FocusLost):
                raise
            except Exception:
                pass
            time.sleep(0.15)
            if int(ai._user32.GetForegroundWindow() or 0) != hwnd:
                return {"ok": False, "code": "no_focus", "error": "The window lost the focus, so nothing was typed."}
            paste_text(text)
        elif action == "focus":
            el.set_focus()
        else:
            raise AppError("bad_args", "Unknown action. Use click, type or focus.")
    except (AppError, Stopped, FocusLost):
        raise
    except Exception as exc:
        return {"ok": False, "code": "act_failed", "error": str(exc)[:200]}
    time.sleep(0.6)  # let the app react before the window is read again
    return {"ok": True, "action": action, "element": element_id}


_SEND_KEYS_SPECIAL = {"+": "{+}", "^": "{^}", "%": "{%}", "~": "{~}", "(": "{(}", ")": "{)}", "{": "{{}", "}": "{}}", "[": "{[}", "]": "{]}"}


def app_keys(name: str, text: str, enter: bool = False) -> dict:
    """Types text (a sum such as 10+2*5/8, a search term, a message) into an app's window, after bringing it to the
    front. Calculator's answer is read back from its display. Never types into password boxes: the window itself
    receives the keys, and the focused control is checked first."""
    try:
        from pywinauto import Desktop
        from pywinauto.keyboard import send_keys
    except ImportError:
        raise AppError("no_uia", "Windows UI Automation (pywinauto) is not installed with the agent.")
    text = str(text or "")
    if not text or len(text) > 500:
        raise AppError("bad_args", "Say what to type (up to 500 characters).")
    hits = find_windows(name)
    if not hits:
        return {"ok": False, "code": "not_open", "error": f"{name or 'That app'} is not open. Open it first."}
    w = hits[0]
    window_op(name, "restore" if w.get("state") == "minimized" else "focus", w["hwnd"])
    window_op(name, "focus", w["hwnd"])
    import time as _t
    _t.sleep(0.4)
    root = Desktop(backend="uia").window(handle=w["hwnd"])
    try:
        root.set_focus()
    except Exception:
        pass
    for el in root.descendants(control_type="Edit"):  # refuse a password box that has the focus
        try:
            if el.has_keyboard_focus() and getattr(el.element_info, "password", False):
                raise AppError("sensitive_field", "NeuroDesk does not type into password boxes.")
        except AppError:
            raise
        except Exception:
            continue
    front = _same_front()
    chunks = [text[i:i + 20] for i in range(0, len(text), 20)]
    for i, chunk in enumerate(chunks):  # in short pieces, so a pause lands within a second
        keys = "".join(_SEND_KEYS_SPECIAL.get(c, c) for c in chunk).replace(" ", "{SPACE}")
        with control.ai_input(f"Type into {name}", front=front):
            if not front():
                raise FocusLost()
            send_keys(keys + ("{ENTER}" if enter and i == len(chunks) - 1 else ""), pause=0.03, with_spaces=True)
    _t.sleep(0.5)
    out = {"ok": True, "typed": text, "window": w.get("title", ""), "enter": bool(enter)}
    if "calculator" in (w.get("title", "") + " " + str(name)).lower():
        try:
            for el in root.descendants():
                if el.element_info.automation_id == "CalculatorResults":
                    out["result"] = re.sub(r"^Display is\s*", "", (el.element_info.name or "").strip())
                    break
        except Exception:
            pass
    return out


_PROFILES = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "NeuroDesk" / "app_profiles"
_CLICKABLE = ("Button", "MenuItem", "TabItem", "Hyperlink", "ListItem", "CheckBox", "RadioButton", "SplitButton", "TreeItem")
_NO_CLICK = re.compile(r"password|delete account|uninstall|format|factory reset", re.I)


def _uia_window(name: str):
    try:
        from pywinauto import Desktop
    except ImportError:
        raise AppError("no_uia", "Windows UI Automation (pywinauto) is not installed with the agent.")
    hits = find_windows(name)
    if not hits:
        raise AppError("not_open", f"{name or 'That app'} is not open. Open it first.")
    w = hits[0]
    window_op(name, "restore" if w.get("state") == "minimized" else "focus", w["hwnd"])
    time.sleep(0.4)
    return w, Desktop(backend="uia").window(handle=w["hwnd"])


def app_scan(name: str) -> dict:
    """Reads an app's controls (name, type, automation id) and saves them as a profile, so the phone can show the app's
    buttons and a text box for it. Electron apps (Claude, Codex, VS Code) only expose controls when Windows
    accessibility is on; the profile says how many were found."""
    w, root = _uia_window(name)
    controls = []
    for el in root.descendants():
        try:
            info = el.element_info
            kind = info.control_type
            label = (info.name or "").strip()
            if kind not in _CLICKABLE + ("Edit", "ComboBox", "Document") or not info.visible:
                continue
            if not label and kind not in ("Edit", "Document"):
                continue
            controls.append({"type": kind, "name": label[:80], "auto_id": info.automation_id or "", "enabled": bool(info.enabled)})
            if len(controls) >= 300:
                break
        except Exception:
            continue
    profile = {"app": name, "process": w.get("process", ""), "title": w.get("title", ""), "scanned": int(time.time()), "controls": controls}
    key = re.sub(r"[^a-z0-9]+", "_", (name or w.get("process", "app")).lower()).strip("_") or "app"
    _PROFILES.mkdir(parents=True, exist_ok=True)
    (_PROFILES / f"{key}.json").write_text(json.dumps(profile, indent=1), encoding="utf-8")
    note = "" if controls else " No controls were exposed: turn Windows accessibility on for this app (Narrator on once, or start it with --force-renderer-accessibility)."
    return {"ok": True, "app": name, "count": len(controls), "controls": controls[:80], "profile": f"{key}.json", "note": note.strip()}


def app_click(name: str, control_name: str) -> dict:
    """Clicks the control with that visible name (exact first, then contains): a project in a list, 'New chat', the
    account menu, 'Log out'. Refuses password and destructive account controls."""
    control_name = str(control_name or "").strip()
    if not control_name or len(control_name) > 80:
        raise AppError("bad_args", "Say which button or menu item to click.")
    if _NO_CLICK.search(control_name):
        raise AppError("sensitive_field", "NeuroDesk does not click that control.")
    w, root = _uia_window(name)
    want = control_name.lower()
    exact, partial = None, None
    for el in root.descendants():
        try:
            info = el.element_info
            if info.control_type not in _CLICKABLE or not info.visible or not info.enabled:
                continue
            label = (info.name or "").strip().lower()
            if label == want:
                exact = el
                break
            if want in label and partial is None:
                partial = el
        except Exception:
            continue
    el = exact or partial
    if el is None:
        return {"ok": False, "code": "no_control", "error": f"I did not find '{control_name}' in {name}. Scan the app to see its controls."}
    control.checkpoint()
    control.note(f"Click {control_name}")
    try:
        if el.element_info.control_type in ("Button", "MenuItem", "Hyperlink") and hasattr(el, "invoke"):
            el.invoke()
        else:
            with control.ai_input():
                el.click_input()
    except (Stopped, FocusLost):
        raise
    except Exception:
        try:
            with control.ai_input():
                el.click_input()
        except (Stopped, FocusLost):
            raise
        except Exception as exc:
            return {"ok": False, "code": "act_failed", "error": str(exc)[:200]}
    return {"ok": True, "clicked": control_name}


def app_prompt(name: str, text: str, send: bool = True) -> dict:
    """Types a prompt into an app's chat box (Claude, Codex, ChatGPT, any AI app) and presses Enter. The text is pasted,
    so long or non-English prompts arrive exactly. Never into a password box."""
    text = str(text or "")
    if not text.strip() or len(text) > 8000:
        raise AppError("bad_args", "Say what to send (up to 8000 characters).")
    w, root = _uia_window(name)
    target = None
    for el in root.descendants():
        try:
            info = el.element_info
            if info.control_type in ("Edit", "Document") and info.visible and info.enabled and not getattr(info, "password", False):
                target = el  # the last one on screen is the message box in chat apps
        except Exception:
            continue
    try:
        if target is not None:
            with control.ai_input(f"Type into {name}"):
                target.click_input()
        time.sleep(0.2)
    except (Stopped, FocusLost):
        raise
    except Exception:
        pass
    paste_text(text)
    if send:
        time.sleep(0.2)
        send_keys("enter")
    return {"ok": True, "sent": bool(send), "window": w.get("title", ""), "found_input": target is not None}


def outlook_mail(day: str = "today", sender: str = "", limit: int = 40) -> dict:
    """The desktop Outlook inbox for one local day (today, yesterday or YYYY-MM-DD), newest first, optionally only from
    one sender. Read through Outlook's own interface; nothing is changed or sent. Only a short preview of each body."""
    import datetime as dt
    try:
        import win32com.client
    except ImportError:
        raise AppError("no_com", "Reading Outlook needs pywin32 with the agent.")
    today = dt.date.today()
    if day == "today":
        want = today
    elif day == "yesterday":
        want = today - dt.timedelta(days=1)
    else:
        try:
            want = dt.date.fromisoformat(day)
        except ValueError:
            raise AppError("bad_args", "The day must be today, yesterday or YYYY-MM-DD.")
    try:
        # only an Outlook that is already open: starting one here could show a first-run wizard and hang
        app = win32com.client.GetActiveObject("Outlook.Application")
    except Exception:
        return {"ok": False, "code": "outlook_closed", "error": "Outlook is not open on the PC. Open it (and sign in) first, then ask again."}
    try:
        ns = app.GetNamespace("MAPI")
        items = ns.GetDefaultFolder(6).Items  # 6 = Inbox
        items.Sort("[ReceivedTime]", True)
    except Exception as exc:
        return {"ok": False, "code": "outlook_unavailable", "error": "Outlook (the desktop app) is not installed or not signed in: " + str(exc)[:120]}
    who = (sender or "").strip().lower()
    out, scanned = [], 0
    for item in items:
        scanned += 1
        if scanned > 600 or len(out) >= max(1, min(int(limit), 80)):
            break
        try:
            received = item.ReceivedTime
            d = dt.date(received.year, received.month, received.day)
            if d > want:
                continue
            if d < want:
                break
            name, addr = str(getattr(item, "SenderName", "") or ""), str(getattr(item, "SenderEmailAddress", "") or "")
            if who and who not in name.lower() and who not in addr.lower():
                continue
            out.append({"n": len(out) + 1, "from": name, "subject": str(item.Subject or "")[:160],
                        "time": f"{received.hour:02d}:{received.minute:02d}", "unread": bool(getattr(item, "UnRead", False)),
                        "preview": re.sub(r"\s+", " ", str(item.Body or ""))[:500]})
        except Exception:
            continue
    return {"ok": True, "day": want.isoformat(), "count": len(out), "emails": out, "sender": sender}


# ---------------------------------------------------------------- one entry point for /apps/op

OPS = {"outlook_mail", "app_scan", "app_click", "app_prompt", "app_keys", "window_op", "app_kill", "ide_open", "ide_file", "recent_projects", "ide_command", "ide_task", "ui_tree", "ui_act", "ui_screen", "ui_point", "system_profile", "window_list", "window_snap"}
CHANGING = {"app_click", "app_prompt", "app_keys", "window_op", "app_kill", "ide_open", "ide_file", "ide_command", "ide_task", "ui_act", "ui_screen", "ui_point", "window_snap"}


def run(op: str, args: dict) -> dict:
    from agent.tools import dev_apps
    a = args or {}
    try:
        if op == "window_list":
            return {"ok": True, "windows": ai.window_list()}
        if op in ("window_op", "window_snap"):
            action = str(a.get("action") or (f"snap:{a.get('position') or 'left'}" if op == "window_snap" else ""))
            if action not in ("focus", "minimize", "maximize", "restore", "close") and not action.startswith("snap:"):
                raise AppError("bad_args", "Unknown window action.")
            return window_op(str(a.get("name") or ""), action, int(a.get("hwnd") or 0), bool(a.get("all")))
        if op == "app_kill":
            return kill_app(str(a.get("name") or ""), int(a.get("pid") or 0))
        if op == "recent_projects":
            return {"ok": True, "projects": dev_apps.recent_projects(a.get("ide") or None)}
        if op == "ide_open":
            return dev_apps.open_ide_folder(str(a.get("ide") or ""), str(a.get("path") or a.get("folder") or ""))
        if op == "ide_file":
            return dev_apps.open_ide_file(str(a.get("ide") or ""), str(a.get("path") or ""), int(a["line"]) if a.get("line") else None)
        if op == "ide_command":
            return ide_command(str(a.get("ide") or ""), str(a.get("command") or ""), str(a.get("folder") or ""))
        if op == "ide_task":
            key = _ide_key(str(a.get("ide") or ""))
            if key == "antigravity":  # route 1: its own chat command
                r = dev_apps.antigravity_prompt(str(a.get("folder") or ""), str(a.get("prompt") or ""))
                if r.get("ok"):
                    return {**r, "route": "cli"}
            return ide_task(key, str(a.get("folder") or ""), str(a.get("prompt") or ""))
        if op == "ui_tree":
            return ui_tree(int(a.get("hwnd") or 0), name=str(a.get("name") or ""))
        if op == "outlook_mail":
            return outlook_mail(str(a.get("day") or "today"), str(a.get("sender") or ""), int(a.get("limit") or 40))
        if op == "app_scan":
            return app_scan(str(a.get("name") or ""))
        if op == "app_click":
            return app_click(str(a.get("name") or ""), str(a.get("control") or ""))
        if op == "app_prompt":
            return app_prompt(str(a.get("name") or ""), str(a.get("text") or ""), a.get("send") is not False)
        if op == "app_keys":
            return app_keys(str(a.get("name") or ""), str(a.get("text") or ""), bool(a.get("enter")))
        if op == "ui_act":
            return ui_act(int(a.get("hwnd") or 0), int(a.get("element") or 0), str(a.get("action") or ""), str(a.get("text") or ""))
        if op == "ui_screen":
            from agent.services import vision_control
            return vision_control.see(int(a.get("hwnd") or 0), str(a.get("name") or ""))
        if op == "ui_point":
            from agent.services import vision_control
            return vision_control.act(int(a.get("hwnd") or 0), str(a.get("action") or ""), a.get("x"), a.get("y"), str(a.get("text") or ""),
                                      str(a.get("key") or ""), int(a.get("delta") or 0), a.get("confirmed") is True)
        if op == "system_profile":
            from agent.services import software
            return {"ok": True, **software.system_profile()}
    except (AppError, Stopped, FocusLost) as exc:
        return {"ok": False, "code": exc.code, "error": exc.message}
    except (TypeError, ValueError):
        return {"ok": False, "code": "bad_args", "error": "Invalid arguments."}
    return {"ok": False, "code": "bad_args", "error": "Unknown operation."}
