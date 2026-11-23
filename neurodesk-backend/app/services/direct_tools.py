"""Requests NeuroDesk can carry out exactly, without asking the AI to write a script.

The AI planner is good at open-ended requests but unreliable at these: it re-opened VS Code instead of
installing an extension, and wrote a Start-Process line that could not run for "open YouTube on this
profile". These are recognised by rules and mapped to tested, fixed actions (see quick_actions.py):

  install / remove / list VS Code extensions   "install the live server extension in vs code"
  open a folder or file in VS Code              "open the Fyp folder in vs code", "open auth.py" (VS Code active)
  open a site in a browser profile in use       "open YouTube on this profile", "open gmail in my last chrome profile"
  open a site                                   "open youtube" (the browser and profile used last, else the default browser)
  system information                            "show system info"

Anything else returns None and goes to the AI planner as before. The PC's current state (what was
opened last) resolves "this", "that" and "same".
"""

import re
from typing import Optional

from app.api import flows
from app.api import quick_actions as q

_VSCODE = re.compile(r"\b(vs\s*code|vscode|visual\s+studio\s+code)\b", re.I)
_EXT_WORD = re.compile(r"\b(extensions?|plugins?|add-?ons?)\b", re.I)
_INSTALL = re.compile(r"\b(install|add|get|download|set\s*up|enable)\b", re.I)
_REMOVE = re.compile(r"\b(uninstall|remove|delete|disable)\b", re.I)
_LIST_EXT = re.compile(r"\b(list|show|what|which)\b.*\b(extensions|plugins)\b", re.I)
_PURPOSE = re.compile(
    r"\s+(?:to|so\s+(?:that\s+)?i\s+can|for|and)\s+(?:run|use|work|start|launch|preview|serve|test|it|work\s+with)\b.*$",
    re.I,
)
_FILLER = {
    "install",
    "add",
    "get",
    "download",
    "setup",
    "set",
    "up",
    "enable",
    "uninstall",
    "remove",
    "delete",
    "disable",
    "please",
    "pls",
    "can",
    "you",
    "the",
    "a",
    "an",
    "extension",
    "extensions",
    "plugin",
    "plugins",
    "addon",
    "addons",
    "add-on",
    "add-ons",
    "in",
    "into",
    "on",
    "for",
    "to",
    "my",
    "vscode",
    "and",
    "it",
    "also",
    "existing",
    "open",
    "opened",
    "current",
    "editor",
    "now",
    "this",
    "that",
    "from",
    "of",
}
_OPEN_IN_CODE = re.compile(r"^\s*(?:please\s+)?open\s+(?:up\s+)?(.+?)\s+(?:in|with|on|using)\s+vscode\s*$", re.I)
_OPEN_CODE_AT = re.compile(r"^\s*(?:please\s+)?open\s+vscode\s+(?:in|at|with|on)\s+(.+?)\s*$", re.I)
_OPEN_PROJECT = re.compile(
    r"^\s*(?:please\s+)?open\s+(?:up\s+)?(?:my\s+|the\s+)?(.+?)\s+(project|folder|workspace|repo|repository|directory)\s*$",
    re.I,
)
_OPEN_FILE = re.compile(
    r"^\s*(?:please\s+)?open\s+(?:up\s+)?(?:the\s+|my\s+)?(?:file\s+)?([\w.\-()]+\.\w{1,8})\s*$", re.I
)
_OPEN_VERB = re.compile(r"\b(open|launch|go\s+to|goto|visit|browse|load|play|watch|search|show)\b", re.I)
_SYSINFO = re.compile(
    r"\b(system|pc|computer|device|laptop)\s+(info|information|details|specs?|specifications)\b|\bspecs\b|\bhow\s+much\s+(ram|memory)\b|\bwhat\s+(cpu|processor)\b",
    re.I,
)
_VSCODE_NAMES = {"visual studio code", "vscode", "vs code", "code", "code.exe"}
_TARGET_WORDS = re.compile(r"\b(my|the|project|folder|workspace|repo|repository|directory)\b", re.I)


def _norm(text: str) -> str:
    return _VSCODE.sub("vscode", " ".join((text or "").split()))


def _extension_query(text: str) -> str:
    t = _PURPOSE.sub("", _norm(text).lower())
    words = [w for w in re.split(r"[\s,]+", t) if w and w not in _FILLER]
    return " ".join(words).strip(" .!?")


def _vscode_active(state: dict) -> bool:
    return str(state.get("active_application") or "").lower() in _VSCODE_NAMES


def _build(action: str, params: dict):
    """(label, plan) from a tested action; None if its own validation refuses the values."""
    try:
        return q._ACTIONS[action][4](params)
    except Exception:
        return None


_CLAUDE = re.compile(r"\bclaude(?:\s+(?:code|app|ai|desktop))?\b", re.I)
_OPEN_CLAUDE = re.compile(
    r"^\s*(?:please\s+)?(?:open|launch|start|run)\s+claude(?:\s+(?:code|app|ai|desktop))?\s*$", re.I
)
_IN_CLAUDE = re.compile(
    r"^\s*(?:please\s+)?(?:select\s+.+?\s+and\s+)?open\s+(?:up\s+)?(?:it\s+)?(.*?)\s*(?:in|with|on|using)\s+claude(?:\s+(?:code|app|ai|desktop))?\s*$",
    re.I,
)
_CLAUDE_IN = re.compile(
    r"^\s*(?:please\s+)?(?:open|launch|start|run)\s+claude(?:\s+(?:code|app|ai))?\s+(?:in|at|on|for|with)\s+(.+?)\s*$",
    re.I,
)
_PROMPT = re.compile(
    r"^\s*(?:please\s+)?(?:(?:ask|tell)\s+claude\s+(?:to\s+)?|(?:give|send)\s+(?:claude\s+)?(?:this\s+|the\s+|a\s+)?prompt\s*(?:to\s+claude)?\s*[:,-]?\s*|prompt\s+claude\s*[:,-]?\s*|in\s+claude\s*[,:]\s*|claude\s*[,:]\s*)(.+)$",
    re.I | re.S,
)
_THIS_PLACE = re.compile(
    r"^(?:this|that|the|same|current|my)?\s*(?:same\s+)?(?:project|folder|workspace|repo|directory)?(?:\s+folder)?$",
    re.I,
)


_SCREENSHOT = re.compile(
    r"\b(screen\s*shot|screen\s*capture|screengrab|snapshot of (?:my|the) screen|capture (?:my|the) screen)s?\b", re.I
)
_ABS_PATH = re.compile(r"([A-Za-z]:\\[^\"<>|?*\r\n]*)")
_OPEN_APP = re.compile(
    r"^\s*(?:please\s+)?(?:open|launch|start|focus|switch\s+to|bring\s+up)\s+(?:the\s+)?(?:app\s+)?(.{2,40}?)(?:\s+app(?:lication)?)?\s*[.!]?\s*$",
    re.I,
)
_NOT_AN_APP = re.compile(
    r"\b(it|this|that|my|folder|file|files|project|website|site|page|tab|tabs|profile|email|mail|inbox|downloads?|documents?|desktop|pictures|videos|music|link|url|settings\s+for|new\s+chat)\b",
    re.I,
)
_PROJECT_RULES = [
    (
        "test",
        re.compile(
            r"^\s*(?:please\s+)?(?:run\s+(?:the\s+|my\s+|all\s+)?tests?|test\s+(?:it|this|the\s+project|my\s+project|the\s+app))\s*[.!]?\s*$",
            re.I,
        ),
    ),
    (
        "install",
        re.compile(
            r"\binstall\s+(?:the\s+|all\s+|its\s+|my\s+)?(?:project\s+)?(?:dependencies|dependency|packages|deps|requirements|modules|node\s+modules)\b",
            re.I,
        ),
    ),
    (
        "build",
        re.compile(
            r"^\s*(?:please\s+)?build\s+(?:it|this|the\s+project|my\s+project|the\s+app|my\s+app|the\s+apk)\s*[.!]?\s*$",
            re.I,
        ),
    ),
    (
        "run",
        re.compile(
            r"^\s*(?:please\s+)?(?:run|start|launch|serve)\s+(?:it|this|the\s+project|my\s+project|the\s+app|my\s+app|the\s+backend|the\s+server|the\s+frontend|the\s+website|the\s+site|the\s+api)\s*(?:again)?\s*[.!]?\s*$",
            re.I,
        ),
    ),
]


def _place_from_state(state: dict) -> str:
    return str(state.get("claude_workspace") or state.get("workspace") or state.get("last_folder") or "")


def _claude_plan(t: str, state: dict):
    if not _CLAUDE.search(t):
        return None
    m = _PROMPT.match(t)
    if m and m.group(1).strip():
        return _build("claude_open", {"target": _place_from_state(state), "prompt": m.group(1).strip()})
    if _OPEN_CLAUDE.match(t):
        return _build("claude_open", {})
    m = _IN_CLAUDE.match(t) or _CLAUDE_IN.match(t)
    if m and _ABS_PATH.fullmatch(m.group(1).strip(" .\"'")):
        return _build("claude_open", {"target": m.group(1).strip(" .\"'")})
    if m:
        raw = m.group(1).strip(" .")
        target = " ".join(_TARGET_WORDS.sub(" ", raw).split())
        if not target or _THIS_PLACE.match(raw):
            # "select this project folder and open in claude": the folder in use
            target = _place_from_state(state)
        return _build("claude_open", {"target": target} if target else {})
    return None


_VOLUME_SET = re.compile(
    r"^\s*(?:please\s+)?(?:(?:set|turn|make|put|change)\s+(?:the\s+|my\s+)?(?:pc\s+|system\s+|computer\s+|laptop\s+)?volume\s+(?:to\s+)?"
    r"|volume\s+(?:to\s+)?)(\d{1,3})\s*%?\s*[.!]?\s*$",
    re.I,
)
_BRIGHTNESS_SET = re.compile(
    r"^\s*(?:please\s+)?(?:(?:set|turn|make|put|change)\s+(?:the\s+|my\s+)?(?:screen\s+|display\s+)?brightness\s+(?:to\s+)?"
    r"|brightness\s+(?:to\s+)?)(\d{1,3})\s*%?\s*[.!]?\s*$",
    re.I,
)
_DARK_MODE = re.compile(
    r"^\s*(?:please\s+)?(?:turn|switch)\s+(?:(on|off)\s+(?:the\s+)?dark\s+mode|(?:the\s+)?dark\s+mode\s+(on|off))\s*[.!]?\s*$"
    r"|^\s*(?:please\s+)?(enable|disable)\s+dark\s+mode\s*[.!]?\s*$",
    re.I,
)
_SETTINGS_OPEN = re.compile(
    r"^\s*(?:please\s+)?(?:open|show)\s+(?:the\s+)?(?:windows\s+)?"
    r"(display|sound|wi-?fi|network|bluetooth|power|notifications|storage|windows\s+update|settings)(?:\s+settings)?\s*[.!]?\s*$",
    re.I,
)


def _settings_plan(t: str):
    """Settings words with a fixed answer: "set volume to 40%", "brightness 70", "turn dark mode on", "open wifi settings".
    The planner is not asked about these. Returns (label, plan) or None (volume up / down are media keys, handled elsewhere)."""
    m = _VOLUME_SET.match(t)
    if m:
        return _build("sys_volume", {"level": m.group(1)})
    m = _BRIGHTNESS_SET.match(t)
    if m:
        return _build("sys_brightness", {"level": m.group(1)})
    m = _DARK_MODE.match(t)
    if m:
        word = (m.group(1) or m.group(2) or m.group(3) or "").lower()
        state = {"on": "on", "enable": "on", "off": "off", "disable": "off"}.get(word, "off")
        return _build("sys_dark_mode", {"state": state})
    m = _SETTINGS_OPEN.match(t)
    if m:
        page = re.sub(r"\s+", " ", m.group(1).lower()).replace("wi-fi", "wifi")
        return _build("sys_settings_page", {"page": page})
    return None


def direct_plan(text: str, state: Optional[dict] = None, user_email: str = ""):
    """(label, plan) for a fixed action; a registry call {"tool", "arguments"} when a choice may be needed
    first (which browser / profile); None for everything else (the AI planner takes it)."""
    state = state or {}
    t = _norm(text)
    if not t or len(t) > 300:
        return None

    settings = _settings_plan(t)
    if settings is not None:
        return settings

    # ---------------- VS Code extensions
    if _EXT_WORD.search(t) or _VSCODE.search(t) or "vscode" in t.lower():
        if _LIST_EXT.search(t) and not _INSTALL.search(t):
            return _build("vscode_list", {})
        # with the word "extension"/"plugin", any of the verbs; without it, only a clear install/remove
        # ("get VS Code ready" is not an extension install)
        explicit = re.search(r"\b(install|uninstall|remove)\b|\badd\b.+\bto\s+vscode\b", t, re.I)
        if (_REMOVE.search(t) or _INSTALL.search(t)) and (_EXT_WORD.search(t) or ("vscode" in t.lower() and explicit)):
            query = _extension_query(t)
            if query:
                return _build("vscode_uninstall" if _REMOVE.search(t) else "vscode_install", {"extension": query})

        # ---------------- opening something in VS Code
        m = _OPEN_IN_CODE.match(t) or _OPEN_CODE_AT.match(t)
        if m and _ABS_PATH.fullmatch(m.group(1).strip(" .\"'")):
            return _build("vscode_open", {"target": m.group(1).strip(" .\"'")})
        if m:
            target = _TARGET_WORDS.sub(" ", m.group(1)).strip(" .")
            target = " ".join(target.split())
            if target:
                return _build("vscode_open", {"target": target})

    if _vscode_active(state):
        m = _OPEN_FILE.match(t)
        if m:
            return _build("vscode_open", {"target": m.group(1), "root": str(state.get("workspace") or "")})
        m = _OPEN_PROJECT.match(t)
        if m and m.group(1).strip():
            return _build("vscode_open", {"target": " ".join(_TARGET_WORDS.sub(" ", m.group(1)).split())})

    # ---------------- Claude: open it, open a folder in it, give it a prompt
    claude = _claude_plan(t, state)
    if claude is not None:
        return claude

    # ---------------- screenshots, sent back to the chat
    if _SCREENSHOT.search(t):
        m = re.search(r"\bof\s+(?:the\s+)?(.+?)(?:\s+(?:window|app|screen))?\s*[.!?]?$", t, re.I)
        target = m.group(1).strip() if m else ""
        if target.lower() in (
            "it",
            "this",
            "that",
            "current state",
            "the current state",
            "my screen",
            "screen",
            "desktop",
            "everything",
        ):
            target = str(state.get("active_application") or "") if target.lower() in ("it", "this", "that") else ""
        if target and not re.fullmatch(r"[A-Za-z0-9 ._()+&'-]{1,60}", target):
            target = ""
        return _build("screenshot_send", {"app": target} if target and target != "browser" else {})

    # ---------------- an exact path: used exactly as given
    m = _ABS_PATH.search(t)
    if m and _OPEN_VERB.search(t):
        path = m.group(1).rstrip(" .\"'")
        if "vscode" in t.lower() or (_vscode_active(state) and not re.search(r"\b(file\s+)?explorer\b", t, re.I)):
            return _build("vscode_open", {"target": path})
        return _build("path_open", {"path": path})

    # ---------------- run / build / install / test the project in use
    root = _place_from_state(state)
    for kind, rx in _PROJECT_RULES:
        if rx.search(t):
            return _build("project_cmd", {"kind": kind, "root": root}) if root else None

    # ---------------- system information (answered on the PC; never an empty plan)
    if _SYSINFO.search(t):
        return _build("sys_info", {})

    # ---------------- a site in a browser
    if _OPEN_VERB.search(t):
        url = flows.url_in(t)
        if url == flows.WEBMAIL:
            url = flows.webmail_url(user_email)
        named = flows._BROWSER_RE.search(t)
        browser = flows._BROWSER_KEY[named.group(1).lower()] if named else None
        same_profile = flows.profile_reference(t) or bool(
            re.search(r"\b(this|that|same|current)\s+(browser|window|chrome|edge|firefox|brave)\b", t, re.I)
        )
        last_browser = state.get("last_browser")
        if same_profile:
            # "this profile" = the one used last on this PC; with a browser named, that browser's last-used profile
            if browser and browser != last_browser:
                return _build(
                    "browser_open_profile",
                    {"browser": browser, "profile": q.LAST_PROFILE, **({"url": url} if url else {})},
                )
            if last_browser:
                profile = state.get("last_browser_profile") or q.LAST_PROFILE
                return _build(
                    "browser_open_profile",
                    {"browser": last_browser, "profile": profile, **({"url": url} if url else {})},
                )
            if browser or url:
                return _build(
                    "browser_open_profile",
                    {"browser": browser or "chrome", "profile": q.LAST_PROFILE, **({"url": url} if url else {})},
                )
        if url:
            # The browser and profile are resolved by the Selection Manager: the ones in use, the user's
            # defaults, the only one installed, or the user is asked (see selection_service.resolve_browser).
            return {"tool": "browser.open", "arguments": {"url": url, **({"browser": browser} if browser else {})}}

    # ---------------- open an app (focused if it is already open, launched if not)
    m = _OPEN_APP.match(t)
    if m:
        name = m.group(1).strip(" .!?")
        if name and not _NOT_AN_APP.search(name) and not flows.url_in(name) and not re.search(r"[\\/.:]", name):
            return _build("app_open", {"name": name})
    return None
