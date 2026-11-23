"""CommandNormalizationService: repairs how a message was typed or spoken without changing what it asks for.

It fixes misspellings of command words and app names, voice-transcription slips, stretched letters and slang, and it
keeps the original message. It never turns a vague phrase into a risky command silently: a phrase that is only a
guess ("died my pc") is flagged `needs_confirmation`, and a correction is never an authorisation to run anything.
Paths, addresses, quoted text and anything with digits or symbols are left alone.
"""

import re
from dataclasses import dataclass, field
from difflib import SequenceMatcher, get_close_matches
from typing import Iterable, List, Optional

# Command words (verbs) and the apps / sites people ask for by name.
VERBS = (
    "open",
    "launch",
    "start",
    "close",
    "quit",
    "exit",
    "run",
    "install",
    "uninstall",
    "delete",
    "remove",
    "move",
    "copy",
    "rename",
    "search",
    "find",
    "show",
    "list",
    "send",
    "download",
    "restart",
    "reboot",
    "shutdown",
    "lock",
    "sleep",
    "minimize",
    "maximize",
    "screenshot",
    "zip",
    "extract",
    "play",
    "pause",
    "mute",
    "stop",
    "cancel",
    "browse",
    "visit",
)
APPS = (
    "chrome",
    "edge",
    "firefox",
    "brave",
    "vscode",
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
    "terminal",
    "powershell",
    "gmail",
    "youtube",
    "google",
    "github",
    "facebook",
    "twitter",
    "linkedin",
    "netflix",
    "claude",
)
_LAUNCH_VERBS = {
    "open",
    "launch",
    "start",
    "close",
    "quit",
    "exit",
    "run",
    "minimize",
    "maximize",
    "uninstall",
    "install",
    "visit",
    "browse",
}

# Misspellings people really make, and what they stand for.
TYPOS = {
    "opne": "open",
    "opn": "open",
    "oepn": "open",
    "lauch": "launch",
    "luanch": "launch",
    "lanch": "launch",
    "strat": "start",
    "satrt": "start",
    "clse": "close",
    "closee": "close",
    "colse": "close",
    "claose": "close",
    "chorme": "chrome",
    "chrom": "chrome",
    "crome": "chrome",
    "chrmoe": "chrome",
    "chrme": "chrome",
    "chome": "chrome",
    "choem": "chrome",
    "firfox": "firefox",
    "firefx": "firefox",
    "frefox": "firefox",
    "vscod": "vscode",
    "vscoode": "vscode",
    "notpad": "notepad",
    "shtudown": "shutdown",
    "shutdwon": "shutdown",
    "shutdow": "shutdown",
    "shtdown": "shutdown",
    "restrat": "restart",
    "resatrt": "restart",
    "restat": "restart",
    "rebbot": "reboot",
    "scrnshot": "screenshot",
    "screnshot": "screenshot",
    "screeshot": "screenshot",
    "screenshoot": "screenshot",
    "downlaod": "download",
    "dwnload": "download",
    "donwload": "download",
    "fodler": "folder",
    "foldr": "folder",
    "flie": "file",
    "fiel": "file",
    "serach": "search",
    "seach": "search",
    "sreach": "search",
    "searh": "search",
    "gogle": "google",
    "googel": "google",
    "gmial": "gmail",
    "gmali": "gmail",
    "yotube": "youtube",
    "youtub": "youtube",
    "youtbe": "youtube",
    "instal": "install",
    "isntall": "install",
    "delte": "delete",
    "deleet": "delete",
    "dleete": "delete",
    "mvoe": "move",
    "cpoy": "copy",
    "renmae": "rename",
    "minmize": "minimize",
    "maximise": "maximize",
    "minimise": "minimize",
    "wnidow": "window",
    "windwo": "window",
    "browsr": "browser",
    "brwoser": "browser",
    "pls": "please",
    "plz": "please",
    "plss": "please",
    "ur": "your",
    "cmputer": "computer",
    "compter": "computer",
    "computr": "computer",
    "laptpo": "laptop",
    "tabb": "tab",
    "taab": "tab",
}

# Speech-to-text slips and spoken forms.
VOICE = [
    (re.compile(r"\bv\.?\s+s\.?\s+(?:code|coat|cod)\b|\bvs\s+(?:coat|cod)\b", re.I), "vscode"),
    (re.compile(r"\bvisual\s+studio\s+(?:coat|cote|cod)\b", re.I), "visual studio code"),
    (re.compile(r"\b(?:shot|short)\s+(?:down|dawn|town)\b", re.I), "shut down"),
    (re.compile(r"\byou\s+tube\b", re.I), "youtube"),
    (re.compile(r"\bg\s+mail\b", re.I), "gmail"),
    (re.compile(r"\bgo\s+gle\b", re.I), "google"),
    (re.compile(r"\bopened\s+(?=(?:chrome|edge|firefox|vscode|notepad|youtube|gmail))", re.I), "open "),
    (re.compile(r"\bopen\s+up\b", re.I), "open"),
    (re.compile(r"\b(?:fire|pull)\s+up\b", re.I), "open"),
    (re.compile(r"\bpower\s+(?:off|down)\b", re.I), "shut down"),
    (re.compile(r"\b(?:switch|turn)\s+off\s+(?=(?:my|the)\s+(?:pc|computer|laptop|machine))", re.I), "shut down "),
]

# Slang that is only a guess at an intent: the correction must be confirmed, never assumed.
GUESSES = [
    (
        re.compile(
            r"\b(?:die|died|dies|dead|kill|killed)\b(?:\s+(?:my|the|this))?\s+(?:pc|computer|laptop|machine)\b", re.I
        ),
        "shut down my PC",
    ),
]

# Ordinary words that must never be "corrected" into a command word.
COMMON = set(
    """
a about after all also an and any are as at back be been before but by can could do does done down for from get give go going good
had has have he her here him his how i if in into is it its just know like look make me more most my new no not now of off on one only
or other our out over please really see she so some than that the their them then there these they this to too under up us use very
want was way we well were what when where which who why will with would you your yes yeah okay ok hi hello hey thanks thank
clothes clock closer notes note code coat core cone phone page pages mail male name names time tab tabs task tasks text
chat chart check class clear click cloud cool cost count create date day days dark data desk disk dock doc docs
edit end file files fine first fix flat folder font form free full game games help home idea image info item items job key
keep kind last left less life line link list live load long lot made main many mark mean mind move music need next
number office part past path pick plan point post power print quick read ready real rest result right room
save say screen send set share side sign site size sort space speed state step store
sure system take talk team tell test thing think today tool top try turn type update user video view voice wait wake watch
week while window work world write year yesterday tomorrow morning night
""".split()
)

_POLITE_LEAD = {
    "please",
    "pls",
    "plz",
    "can",
    "could",
    "would",
    "will",
    "you",
    "hey",
    "hi",
    "ok",
    "okay",
    "kindly",
    "just",
    "now",
    "neurodesk",
}
_PROTECTED = re.compile(r"[\\/:@.\d_#=&?%]|^https?|^www")
_QUOTED = re.compile(r"(\"[^\"]*\"|'[^']*')")


@dataclass
class Change:
    kind: str  # typo | fuzzy | voice | repeat | guess
    src: str
    dst: str
    confidence: float


@dataclass
class Normalized:
    original: str
    text: str
    changes: List[Change] = field(default_factory=list)
    confidence: float = 1.0
    needs_confirmation: bool = False
    confirm_phrase: Optional[str] = None

    @property
    def changed(self) -> bool:
        return " ".join(self.text.lower().split()) != " ".join(self.original.lower().split())


def _known(word: str, extra: Iterable[str]) -> bool:
    w = word.lower()
    return w in COMMON or w in VERBS or w in APPS or w in TYPOS.values() or w in extra


def _squeeze(word: str, extra: Iterable[str]) -> Optional[str]:
    """'pleeease' / 'opeeen' -> the real word, if collapsing the stretched letters gives one."""
    if not re.search(r"(.)\1\1", word):
        return None
    for run in (2, 1):
        cand = re.sub(r"(.)\1{2,}", lambda m: m.group(1) * run, word)
        if _known(cand, extra) or cand.lower() in TYPOS:
            return TYPOS.get(cand.lower(), cand)
    return None


def _fuzzy(word: str, pool: Iterable[str], cutoff: float = 0.8) -> Optional[tuple]:
    hits = get_close_matches(word.lower(), list(pool), n=1, cutoff=cutoff)
    if not hits:
        return None
    return hits[0], SequenceMatcher(None, word.lower(), hits[0]).ratio()


def _fix_tokens(text: str, extra: set) -> tuple:
    changes: List[Change] = []
    parts = _QUOTED.split(text)
    for i, part in enumerate(parts):
        if i % 2 == 1:  # quoted text is the user's own words
            continue
        tokens = re.split(r"(\s+)", part)
        prev_word, word_index, lead = (
            "",
            -1,
            0,
        )  # `lead`: leading politeness words, so "please opne chrome" still has its verb in slot 1
        for j, tok in enumerate(tokens):
            if not tok.strip():
                continue
            word_index += 1
            core = tok.strip(".,!?;:")
            tail = tok[len(core) :] if tok.startswith(core) else ""
            if not core or _PROTECTED.search(core):
                prev_word = core.lower()
                continue
            low = core.lower()
            if word_index == lead and low in _POLITE_LEAD:
                lead += 1
            fixed: Optional[str] = None
            kind, conf = "typo", 0.95
            squeezed = _squeeze(low, extra)
            if low in TYPOS:
                fixed = TYPOS[low]
            elif squeezed:
                fixed, kind, conf = squeezed, "repeat", 0.95
            elif len(low) >= 4 and low.isalpha() and not _known(low, extra):
                if word_index == lead:  # the command word: the first word, after any politeness
                    hit = _fuzzy(low, VERBS)
                    if hit:
                        fixed, kind, conf = hit[0], "fuzzy", min(0.9, hit[1])
                if fixed is None and prev_word in _LAUNCH_VERBS:  # the thing to open / close
                    hit = _fuzzy(low, list(APPS) + sorted(extra))
                    if hit:
                        fixed, kind, conf = hit[0], "fuzzy", min(0.9, hit[1])
            if fixed and fixed.lower() != low:
                if core[:1].isupper():
                    fixed = fixed[:1].upper() + fixed[1:]
                changes.append(Change(kind, core, fixed, conf))
                tokens[j] = fixed + tail
                prev_word = fixed.lower()
            else:
                prev_word = low
        parts[i] = "".join(tokens)
    return "".join(parts), changes


def normalize(text: str, known_names: Iterable[str] = ()) -> Normalized:
    """`known_names`: words that are real on this PC (installed app names), so they are never "fixed" and can be matched."""
    original = text or ""
    cleaned = " ".join(original.split())
    extra = {n.lower() for n in known_names if n and len(n) >= 3 and " " not in n}
    changes: List[Change] = []

    for rx, dst in VOICE:
        new = rx.sub(dst, cleaned)
        if new != cleaned:
            changes.append(Change("voice", rx.pattern, dst.strip(), 0.9))
            cleaned = new
    cleaned, token_changes = _fix_tokens(cleaned, extra)
    changes.extend(token_changes)

    needs, phrase = False, None
    for rx, dst in GUESSES:
        m = rx.search(cleaned)
        if m:
            changes.append(Change("guess", m.group(0), dst, 0.5))
            needs, phrase = True, dst
            break

    conf = min([c.confidence for c in changes], default=1.0)
    return Normalized(
        original=original,
        text=cleaned,
        changes=changes,
        confidence=conf,
        needs_confirmation=needs,
        confirm_phrase=phrase,
    )
