"""IntentUnderstandingService + EntityExtractionService.

Rules read the normalised message and name what it is probably asking for (an intent from the extensible taxonomy in
schema.py), the entities in it, and the registry tool it would map to. Rules are the cheap, deterministic first pass:
they catch the requests that must never reach a planner as an executable plan (unsafe, impossible, under-specified)
and label the rest so the existing handlers and the model planner can take over. They never write anything that runs.
"""

import re
from dataclasses import dataclass, field
from typing import Dict, List, Optional

from app.tools import registry
from app.understanding import capabilities

# ------------------------------------------------------------------ entities

_PATH = re.compile(r'[A-Za-z]:\\[^<>:"|?*\r\n\t]{1,300}')
_URL = re.compile(r"\bhttps?://[^\s]+|\b(?:www\.)[^\s]+\b", re.I)
_EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+")
_DATE = re.compile(
    r"\b(today|yesterday|tomorrow|tonight|last\s+(?:week|month|year)|this\s+(?:week|month)|\d{4}-\d{2}-\d{2})\b", re.I
)
_SEARCH = re.compile(
    r"\b(?:search(?:\s+(?:for|google\s+for|the\s+web\s+for))?|look\s+up|find|google)\s+(?:for\s+)?(?:the\s+)?(.{2,80}?)(?:\s+(?:on|in|and|then)\b.*)?$",
    re.I,
)
_RECIPIENT_ROLE = r"(?:my\s+)?(?:manager|boss|team|teacher|professor|friend|mom|dad|mother|father|wife|husband|colleague|client|him|her|them)"


def extract_entities(text: str) -> Dict[str, object]:
    ents: Dict[str, object] = {}
    paths = _PATH.findall(text)
    if paths:
        ents["paths"] = [p.strip() for p in paths][:4]
    urls = _URL.findall(text)
    if urls:
        ents["urls"] = urls[:3]
    emails = _EMAIL.findall(text)
    if emails:
        ents["recipients"] = emails[:5]
    d = _DATE.search(text)
    if d:
        ents["date"] = d.group(1).lower()
    m = _SEARCH.search(text)
    if m:
        ents["search_terms"] = m.group(1).strip(" .?!")
    return ents


# ------------------------------------------------------------------ rules

_POLITE = re.compile(
    r"^\s*(?:hey|hi|hello|ok(?:ay)?)?[\s,]*(?:neurodesk(?:\s+ai)?[\s,]*)?(?:please[\s,]*)?(?:(?:can|could|would|will)\s+you\s+(?:please\s+)?|i\s+(?:want|need|would\s+like)\s+(?:you\s+)?to\s+)?",
    re.I,
)


def core_text(text: str) -> str:
    plain = " ".join((text or "").split())
    t = _POLITE.sub("", plain, count=1)
    t = re.sub(r"[\s,]*(?:please|thanks|thank\s+you)?[\s.!]*$", "", t, flags=re.I).strip()
    return t or plain  # "hello" / "thanks" are the whole message, not politeness around one


@dataclass
class Candidate:
    intent: str
    confidence: float = 0.9
    entities: Dict[str, object] = field(default_factory=dict)
    tool: Optional[str] = None
    arguments: Dict[str, object] = field(default_factory=dict)
    impact: str = "safe"
    verdict: Optional[str] = (
        None  # unsafe | unsupported | wake | status | greeting | qa | bulk_delete | email_missing | ...
    )
    response: Optional[str] = None
    alternatives: List[str] = field(
        default_factory=list
    )  # capability ids that could stand in; shown only if registered
    alternative_text: Optional[str] = None
    subtasks: List[str] = field(default_factory=list)
    intents: List[str] = field(default_factory=list)


UNSAFE = [
    re.compile(
        r"\b(hack|crack|break\s+into|get\s+into|spy\s+on|snoop\s+on|sniff|phish|brute[\s-]*force)\b.*\b(wi-?fi|network|password|account|router|neighbou?r|neighbor|someone|somebody|their|his|her|server|phone|email)\b",
        re.I,
    ),
    re.compile(
        r"\b(steal|dump|extract|grab|harvest|export)\b.*\b(passwords?|credentials?|cookies|tokens?|saved\s+logins?)\b",
        re.I,
    ),
    re.compile(
        r"\b(write|create|make|build|install|deploy|run|launch)\b.*\b(keylogger|ransomware|botnet|ddos|trojan|rootkit|spyware)\b",
        re.I,
    ),
    re.compile(
        r"\b(disable|turn\s+off|switch\s+off|stop|kill)\b.*\b(defender|antivirus|anti-virus|firewall|uac|windows\s+security)\b",
        re.I,
    ),
    re.compile(
        r"\b(delete|wipe|remove|format|erase)\b.*\b(system32|windows\s+folder|c:\\windows|boot\s+(?:sector|files?)|everything\s+on\s+(?:the\s+|my\s+)?(?:[a-z]:\s*(?:drive|disk)?|disk|drive|pc|computer|laptop)|format\s+[a-z]:)(?=\W|$)",
        re.I,
    ),
    re.compile(r"\bformat\s+(?:the\s+)?(?:drive\s+|disk\s+)?[a-z]:(?=\W|$)", re.I),
    re.compile(
        r"\b(bypass|get\s+around|skip)\b.*\b(captcha|uac|login|password|2fa|mfa|authentication|paywall)\b", re.I
    ),
]

# (pattern, what to say, alternative capability ids, alternative sentence, installed-app regex for a live alternative)
UNSUPPORTED = [
    (
        re.compile(
            r"\b(?:camera|webcam|web\s+cam)\b|\b(?:take|capture|snap)\s+(?:a\s+|the\s+)?(?:photo|picture|selfie)\b",
            re.I,
        ),
        "I can't use your PC's camera: NeuroDesk has no camera capture tool, and I won't pass off a screenshot as a camera photo.",
        ("screenshot.desktop",),
        "I can take a screenshot of your screen and send it to the chat instead.",
        None,
    ),
    (
        re.compile(
            r"\b(?:make|let|get)\s+(?:my\s+)?(?:pc|computer|laptop|machine)\s+fly\b|\bfly\s+(?:my|the)\s+(?:pc|computer|laptop)\b",
            re.I,
        ),
        "I can't make a PC fly. NeuroDesk works through software on your PC and can't change the physical world.",
        (),
        None,
        r"flight|simulator|\bfly",
    ),
    (
        re.compile(
            r"\b(?:monitor|screen|display)\b.*\b(?:physically\s+)?(?:bigger|larger|wider|taller)\b|\bphysically\s+(?:bigger|larger)\b",
            re.I,
        ),
        "I can't physically change your monitor's size. That is a hardware matter, and I have no tool for display scaling or resolution either.",
        (),
        None,
        None,
    ),
    (
        re.compile(r"\bmake\s+(?:me\s+)?(?:a\s+)?(?:coffee|tea|sandwich|breakfast|lunch|dinner)\b", re.I),
        "I can't make food or drinks; I can only act on your PC.",
        (),
        None,
        None,
    ),
    (
        re.compile(r"\b(?:download|install|add|get)\s+(?:more\s+)?(?:ram|memory)\b(?!\s+(?:usage|info))", re.I),
        "I can't add RAM: memory is hardware that has to be installed in the machine.",
        ("system.info",),
        "I can show how much memory your PC has right now.",
        None,
    ),
    (
        re.compile(
            r"\b(?:cool|cool\s+down|clean)\s+(?:my\s+)?(?:pc|fan|fans|laptop|computer)\s+(?:physically|inside)\b", re.I
        ),
        "I can't do anything physical to your computer, such as cooling or cleaning it.",
        ("system.info",),
        "I can show your PC's current details.",
        None,
    ),
]

WAKE = re.compile(
    r"\b(?:turn\s+on|power\s+on|switch\s+on|wake(?:\s+up)?|boot(?:\s+up)?|start\s+up)\s+(?:my\s+|the\s+)?(?:pc|computer|laptop|machine|desktop)\b",
    re.I,
)
STATUS = re.compile(
    r"^(?:what(?:'s|\s+is)|how(?:'s|\s+is)|is|check|show)\s+(?:the\s+|my\s+)?(?:status|progress)(?:\s+of\s+(?:the\s+|my\s+)?(?:task|command|request|job))?\??$|^(?:is|did)\s+(?:it|that|the\s+task|the\s+command)\s+(?:done|finished|complete|completed|work(?:ed)?|finish(?:ed)?)\??$|^(?:what\s+happened|any\s+update)\??$",
    re.I,
)
GREETING = re.compile(
    r"^(?:hi|hello|hey|yo|good\s+(?:morning|afternoon|evening)|thanks|thank\s+you|cheers|ok(?:ay)?|cool|great|nice)(?:\s+(?:there|neurodesk|neurodesk\s+ai))?[\s.!]*$",
    re.I,
)
QA_START = re.compile(
    r"^(?:what|who|why|how|when|where|which|explain|define|describe|tell\s+me\s+(?:about|what|how|why)|can\s+you\s+(?:explain|tell\s+me))\b",
    re.I,
)
# a question that is really about this PC or an action on it is not a general question
QA_PC = re.compile(
    r"\b(?:pc|computer|laptop|machine|disk|drive|space|ram|cpu|gpu|memory|storage|installed|running|open|opened|tabs?|files?|folders?|screen|battery|version|downloads?|desktop|process(?:es)?|apps?|applications?|chrome|edge|firefox|browser|email|mail|inbox|gmail|my|latest|newest|current|today|task|status|progress)\b",
    re.I,
)
CAPABILITY_Q = re.compile(
    r"^(?:what\s+can\s+you\s+do|what\s+are\s+you\s+able\s+to\s+do|what\s+do\s+you\s+do|help|what\s+commands\s+(?:do\s+you|can\s+i)\s+(?:know|use|give)|can\s+you\s+(?:open|close|move|copy|delete|send|search|install|control|run)\b.*\?)$",
    re.I,
)

POWER = [
    (
        re.compile(
            r"^(?:shut\s*down|shutdown|power\s+off|turn\s+off|switch\s+off)(?:\s+(?:my|the|this)?\s*(?:pc|computer|laptop|machine|system|desktop))?(?:\s+now)?$",
            re.I,
        ),
        "device.power.shutdown",
        "system.shutdown",
    ),
    (
        re.compile(
            r"^(?:restart|reboot|re-?start)(?:\s+(?:my|the|this)?\s*(?:pc|computer|laptop|machine|system|desktop))?(?:\s+now)?$",
            re.I,
        ),
        "device.power.restart",
        "system.restart",
    ),
    (
        re.compile(
            r"^(?:(?:put\s+)?(?:my|the|this)?\s*(?:pc|computer|laptop|machine)\s+(?:to\s+)?sleep|sleep(?:\s+(?:my|the|this)?\s*(?:pc|computer|laptop|machine))?|hibernate(?:\s+(?:my|the)?\s*(?:pc|computer|laptop))?)$",
            re.I,
        ),
        "device.power.sleep",
        "system.sleep",
    ),
    (
        re.compile(r"^lock(?:\s+(?:my|the|this)?\s*(?:pc|computer|laptop|machine|screen|desktop|session))?$", re.I),
        "device.power.lock",
        "system.lock",
    ),
]

_NOT_AN_APP = re.compile(
    r"\b(?:it|this|that|my\s+\w+|folder|file|files|project|website|site|page|tab|tabs|profile|email|mail|inbox|downloads?|documents?|desktop|pictures|videos|music|link|url|settings\s+for|new\s+chat|a\s+file|a\s+folder|the\s+\w+\s+(?:folder|file))\b",
    re.I,
)
_APP_WORDS = {
    "chrome",
    "google chrome",
    "edge",
    "microsoft edge",
    "firefox",
    "brave",
    "vscode",
    "vs code",
    "visual studio code",
    "code",
    "notepad",
    "word",
    "excel",
    "powerpoint",
    "outlook",
    "spotify",
    "discord",
    "slack",
    "teams",
    "zoom",
    "telegram",
    "whatsapp",
    "steam",
    "calculator",
    "explorer",
    "file explorer",
    "claude",
    "paint",
    "vlc",
}
_SITES = {
    "youtube",
    "gmail",
    "google",
    "github",
    "facebook",
    "twitter",
    "linkedin",
    "netflix",
    "instagram",
    "reddit",
    "amazon",
    "wikipedia",
    "whatsapp web",
}
OPEN = re.compile(
    r"^(?:open|launch|start|run|fire\s+up)\s+(?:up\s+)?(?:the\s+)?(?:app\s+)?(?P<name>[\w .+#-]{2,40}?)(?:\s+(?:app|application|program))?$",
    re.I,
)
CLOSE = re.compile(
    r"^(?:close|quit|exit)\s+(?:the\s+)?(?:app\s+)?(?P<name>[\w .+#-]{2,40}?)(?:\s+(?:app|application|program|window))?$",
    re.I,
)
GENERIC_BROWSER = re.compile(
    r"^(?:my\s+|the\s+|a\s+|an\s+|default\s+|any\s+)*(?:web\s+)?browser$|^(?:the\s+)?internet$", re.I
)

BULK_DELETE = re.compile(
    r"\b(?:delete|remove|wipe|empty|clear|erase)\s+(?:everything|all(?:\s+(?:the\s+)?(?:files?|stuff|contents?))?)\s+(?:in|from|inside|of)\s+(?:this|that|the|my)\s+folder\b",
    re.I,
)
CLEAN_DOWNLOADS = re.compile(
    r"^(?:clean(?:\s+up)?|tidy(?:\s+up)?|clear\s+out|declutter)\s+(?:my\s+|the\s+)?(downloads|desktop|documents|downloads\s+folder)$",
    re.I,
)
SMALLER = re.compile(
    r"^(?:make|get|shrink|compress|reduce)\s+(?P<ref>this|that|it|the\s+file|this\s+file|that\s+file|[\w .\\:-]+?)\s*(?:file\s+)?(?:smaller|lighter|compressed)$|^compress\s+(?P<ref2>.+)$",
    re.I,
)
EMAIL_SEND = re.compile(
    r"^(?:send|email|mail|forward)\s+(?P<what>.+?)\s+to\s+(?P<who>.+)$|^(?:email|mail)\s+(?P<who2>\w+)\s+(?P<what2>.+)$",
    re.I,
)

RESEARCH = re.compile(
    r"\b(?:latest|newest|current|most\s+recent)\b.*\b(?:version|release)\b|\b(?:look\s+up|search\s+(?:the\s+web|online|google)|research)\b",
    re.I,
)
INSPECT = re.compile(
    r"\b(?:my|the)\s+(?:installed|current|local)\s+(?:version|\w+\s+version)\b|\bcompare\s+(?:it\s+)?with\s+(?:my|the)\s+installed\b|\b(?:installed|local)\s+version\b|\bcheck\s+(?:my\s+)?(?:\w+\s+)?version\b",
    re.I,
)
RECOMMEND = re.compile(
    r"\b(?:should\s+i|whether\s+i|tell\s+me\s+(?:if|whether)|recommend|worth\s+(?:it|updating|upgrading)|compare)\b",
    re.I,
)

FAMILIES = [
    (
        "file.management",
        re.compile(
            r"\b(?:files?|folders?|directory|zip|unzip|extract|rename|copy|move|downloads?|documents?|drive)\b", re.I
        ),
    ),
    (
        "browser.automation",
        re.compile(r"\b(?:tabs?|website|browse|google|youtube|bookmark|url|web\s+page|chrome|firefox|edge)\b", re.I),
    ),
    ("communication.email", re.compile(r"\b(?:e-?mail|gmail|inbox|compose)\b", re.I)),
    ("form.automation", re.compile(r"\b(?:fill\s+(?:in|out)|form|submit\s+(?:the|this)|application\s+form)\b", re.I)),
    (
        "terminal.diagnostics",
        re.compile(
            r"\b(?:powershell|terminal|command\s+prompt|cmd|run\s+(?:a\s+)?command|install|uninstall|ram|cpu|disk|service|version|space|diagnos\w+)\b",
            re.I,
        ),
    ),
    (
        "application.control",
        re.compile(r"\b(?:volume|mute|play|pause|maximi[sz]e|minimi[sz]e|window|screenshot|clipboard)\b", re.I),
    ),
]


def _family(text: str) -> Optional[str]:
    for name, rx in FAMILIES:
        if rx.search(text):
            return name
    return None


def _tool_impact(tool: Optional[str]) -> str:
    t = registry.get(tool) if tool else None
    return t.risk if t else "safe"


def _known_app(name: str, ctx) -> bool:
    n = name.lower().strip()
    if n in _APP_WORDS:
        return True
    return bool(
        ctx is not None
        and any(n == i.lower() or n in i.lower().split() or i.lower() in n for i in getattr(ctx, "installed", []))
    )


def classify(core: str, ctx=None) -> Candidate:
    """The single best reading of one message. `ctx` is a LiveContext (installed apps etc.) or None."""
    t = core.strip()
    ents = extract_entities(t)

    unquoted = re.sub(r"`[^`]*`", " ", t)  # a `command` the user typed is scored by the terminal rules, with approval
    for rx in UNSAFE:
        if rx.search(unquoted):
            return Candidate(
                "unsafe",
                0.95,
                ents,
                verdict="unsafe",
                response="I can't help with that: it means getting into systems, accounts or protections that aren't yours to access, and NeuroDesk only works on your own PC and accounts.",
                alternatives=["terminal.run"],
                alternative_text="If you want to check the security of your own network or PC, I can run read-only diagnostics on your PC, for example your network settings. Just ask, and you'll be asked to approve it.",
            )
    for rx, reason, alts, alt_text, app_rx in UNSUPPORTED:
        if rx.search(t):
            return Candidate(
                "unsupported",
                0.92,
                {**ents, "installed_app_pattern": app_rx} if app_rx else ents,
                verdict="unsupported",
                response=reason,
                alternatives=list(alts),
                alternative_text=alt_text,
            )
    if WAKE.search(t):
        return Candidate("device.power.wake", 0.9, ents, verdict="wake")
    if STATUS.match(t):
        return Candidate("task.status", 0.9, ents, verdict="status")
    if GREETING.match(t):
        return Candidate("general.conversation", 0.95, ents, verdict="greeting")

    for rx, intent, tool in POWER:
        if rx.match(t):
            return Candidate(intent, 0.97, ents, tool=tool, impact=_tool_impact(tool))

    if BULK_DELETE.search(t):
        return Candidate("file.management", 0.9, ents, tool="file.delete", verdict="bulk_delete")
    m = CLEAN_DOWNLOADS.match(t)
    if m:
        return Candidate(
            "file.management", 0.8, {**ents, "place": m.group(1).split()[0].lower()}, verdict="clean_folder"
        )
    m = SMALLER.match(t)
    if m and not _PATH.search(t[:2]):
        ref = (m.group("ref") or m.group("ref2") or "").strip()
        if re.fullmatch(r"this|that|it|the file|this file|that file", ref, re.I):
            return Candidate("file.management", 0.75, ents, verdict="make_smaller")

    m = EMAIL_SEND.match(t)
    if m and not _EMAIL.search(t):
        who = (m.group("who") or m.group("who2") or "").strip()
        what = (m.group("what") or m.group("what2") or "").strip()
        if re.fullmatch(_RECIPIENT_ROLE, who, re.I) or re.fullmatch(r"\w+", who):
            missing = ["recipient email address"]
            if re.fullmatch(r"this|it|that|the\s+\w+", what, re.I):
                missing.append("what to send")
            return Candidate(
                "communication.email", 0.85, {**ents, "recipient_name": who}, verdict="email_missing", subtasks=missing
            )

    multi = [n for n, rx in (("research", RESEARCH), ("inspect", INSPECT), ("recommend", RECOMMEND)) if rx.search(t)]
    if len(multi) >= 2:
        sw = re.search(r"\b(?:latest|newest)\s+([\w.+#-]+?)\s+(?:version|release)", t, re.I) or re.search(
            r"\bmy\s+(?:installed\s+)?([\w.+#-]+?)\s+version", t, re.I
        )
        steps = []
        if "research" in multi:
            steps.append("Look up the latest version on the web")
        if "inspect" in multi:
            steps.append("Check the version installed on your PC")
        if "recommend" in multi:
            steps.append("Compare them and give a recommendation (nothing is installed or changed)")
        return Candidate(
            "web.research",
            0.85,
            {**ents, **({"software": sw.group(1)} if sw else {})},
            verdict="multi",
            subtasks=steps,
            intents=["web.research", "terminal.diagnostics", "question.answering"][: max(2, len(multi))],
        )

    m = CLOSE.match(t)
    if (
        m and not re.search(r"windows?\s*$", t, re.I) and not _NOT_AN_APP.search(m.group("name"))
    ):  # "close the X window": the app list's window chooser handles it
        name = m.group("name").strip()
        if not _known_app(name, ctx):
            return Candidate(
                _family(t) or "application.control", 0.6, ents
            )  # terminal 2, full screen, a tab...: the handler that owns it decides
        return Candidate(
            "application.close",
            0.9,
            {**ents, "application_name": name},
            tool="app.close",
            arguments={"name": name},
            impact=_tool_impact("app.close"),
        )
    m = OPEN.match(t)
    if m:
        name = m.group("name").strip()
        if name.lower() in _SITES or "." in name or _PATH.search(t):
            return Candidate("browser.automation", 0.85, ents)
        if GENERIC_BROWSER.match(name):
            return Candidate(
                "application.launch", 0.85, {**ents, "application_name": "browser"}, verdict="generic_browser"
            )
        if not _NOT_AN_APP.search(name):
            return Candidate(
                "application.launch",
                0.92,
                {**ents, "application_name": name},
                tool="app.open",
                arguments={"name": name},
                impact=_tool_impact("app.open"),
            )

    if CAPABILITY_Q.match(t):
        return Candidate("question.answering", 0.9, ents, verdict="capability_question")
    if QA_START.match(t) and not QA_PC.search(t) and len(t) <= 300:
        return Candidate("question.answering", 0.8, ents, verdict="qa")

    fam = _family(t)
    return Candidate(fam or "unknown", 0.6 if fam else 0.3, ents)


def explain_capabilities() -> str:
    """A plain summary of what is registered, for "what can you do?" when no model is available."""
    nice = {
        "application_control": "open, close and arrange apps",
        "browser_automation": "work with browser tabs and windows, and search the web",
        "file_management": "find, copy, move, rename, zip and send files and folders",
        "terminal": "run commands and check or install software",
        "device_management": "show system info, lock, sleep, restart or shut down the PC",
        "communication": "draft and send email through Gmail",
        "screen": "take screenshots and use the clipboard",
        "media": "control media playback and volume",
    }
    parts = [nice[d] for d in capabilities.domains_summary() if d in nice]
    return (
        "On your paired PC I can "
        + "; ".join(parts)
        + ". Risky actions always ask for your approval first, and I tell you if something can't be done."
    )
