"""Recognises requests that need the user to choose something, and says which action starts them.

  "find zain cv.pdf in downloads"      -> search the PC, the phone lists the matches, the user picks one
  "open chrome and go to youtube"      -> list Chrome's profiles, the user picks one, Chrome opens with it

This is deliberately rule-based (fast, predictable, nothing to go wrong with the AI service): it only
claims a request when it is clearly one of these; everything else returns {"flow": null} and the
normal AI planner handles it.
"""
import re
from difflib import SequenceMatcher
from typing import Optional
from urllib.parse import quote

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field

from app.api.deps import get_current_user
from app.database.models import User

router = APIRouter(prefix="/flows", tags=["Flows"])

_BROWSER_RE = re.compile(r"\b(google chrome|microsoft edge|mozilla firefox|chrome|edge|firefox|brave)\b", re.I)
_BROWSER_KEY = {"google chrome": "chrome", "chrome": "chrome", "microsoft edge": "edge", "edge": "edge",
                "mozilla firefox": "firefox", "firefox": "firefox", "brave": "brave"}
_BROWSER_LABEL = {"chrome": "Chrome", "edge": "Edge", "firefox": "Firefox", "brave": "Brave"}
_OPEN_VERB = re.compile(r"\b(open|launch|start|run|go to|goto|browse|visit|search|watch|play|load|show|use|switch to)\b", re.I)

_SITES = {
    "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google drive": "https://drive.google.com",
    "drive": "https://drive.google.com", "google maps": "https://maps.google.com", "maps": "https://maps.google.com",
    "github": "https://github.com", "facebook": "https://www.facebook.com", "instagram": "https://www.instagram.com",
    "twitter": "https://x.com", "linkedin": "https://www.linkedin.com", "whatsapp": "https://web.whatsapp.com",
    "netflix": "https://www.netflix.com", "amazon": "https://www.amazon.com", "wikipedia": "https://www.wikipedia.org",
    "reddit": "https://www.reddit.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai",
    "outlook": "https://outlook.live.com/mail", "google": "https://www.google.com",
}
_URL_RE = re.compile(r"https?://\S+|\b(?:[a-z0-9-]+\.)+(?:com|org|net|io|pk|edu|gov|co|dev|app|ai|info|me|tv)\b\S*", re.I)
_SEARCH_RE = re.compile(
    r"\bsearch(?:\s+for)?\s+(.+?)(?:\s+(?:on|in|with|using|via)\s+(?:the\s+)?(?:browser|google chrome|chrome|microsoft edge|edge|mozilla firefox|firefox|brave|youtube|google)\b.*)?$",
    re.I,
)

_EXT = r"(?:pdf|docx?|xlsx?|pptx?|txt|csv|zip|rar|7z|png|jpe?g|gif|mp4|mkv|mp3|wav|apk|exe|msi|json|xml|html?)"
_FILE_WORD = re.compile(r"\b(file|files|document|documents|pdf|docx?|excel|spreadsheet|presentation|photo|picture|image|video|resume|cv)\b", re.I)
_FILE_VERB = re.compile(r"\b(find|search(?:\s+for)?|locate|look(?:ing)?\s+for|get|give|send|fetch|bring|share|show|where\s+is)\b", re.I)
_QUOTED = re.compile(r"[\"“‘'](.{2,100}?)[\"”’']")
_NAME_WITH_EXT = re.compile(r"((?:[\w\-()]+[ _]){0,5}[\w\-()]+\.(?:%s))\b" % _EXT, re.I)
_AFTER_VERB = re.compile(
    r"\b(?:find|search(?:\s+for)?|locate|look(?:ing)?\s+for|get|give(?:\s+me)?|send(?:\s+me)?|fetch|bring(?:\s+me)?|share|show(?:\s+me)?|where\s+is)\s+"
    r"(?:me\s+)?(?:the\s+|this\s+|my\s+|a\s+|an\s+)*(?:(?:file|photo|picture|image|video|document|pdf)\s+)?(?:named\s+|called\s+)?(.+?)(?:\s+(?:from|in|on|inside|under|within)\b.*)?$",
    re.I,
)
_FOLDER_WORDS = [("downloads", r"\bdownloads?\b"), ("documents", r"\bdocuments?\s+(?:folder|directory)\b|\b(?:in|from)\s+(?:my\s+)?documents\b"),
                 ("desktop", r"\bdesktop\b"), ("pictures", r"\b(?:pictures|photos)\s*(?:folder)?\b"),
                 ("music", r"\bmusic\b"), ("videos", r"\bvideos\b")]
_EVERYWHERE = re.compile(r"\b(everywhere|whole pc|entire pc|all drives|any(?:where| drive))\b", re.I)
_FILLER_END = re.compile(r"\b(file|please|pls|for me|now)\b\s*$", re.I)


# "this profile", "my last profile", "the same proile" (typos included): the user means one already in use,
# so there is nothing to choose; app/services/direct_tools.py opens it straight away.
_PROFILE_LIKE = {"profile", "profiles", "profil", "proile", "porfile", "profle", "prifile", "proio", "prfile", "profiel", "profie"}
_NOT_PROFILE = {"project", "projects", "program", "programs", "process", "problem", "product", "products", "prompt", "provide", "proof", "promo"}
_SAME_WORD = re.compile(r"\b(this|that|same|last|current|existing|previous|recent|already|active|opened|open|my)\b", re.I)


def _is_profile_word(word: str) -> bool:
    w = word.lower()
    if w in _NOT_PROFILE or len(w) < 4 or len(w) > 9:
        return False
    if w in _PROFILE_LIKE:
        return True
    return w.startswith("pr") and SequenceMatcher(None, w, "profile").ratio() >= 0.6


def profile_reference(text: str) -> bool:
    """True for "on this profile", "my last chrome profile", "same proio" (a profile already in use)."""
    words = re.findall(r"[A-Za-z]+", text or "")
    for i, w in enumerate(words):
        if _is_profile_word(w) and any(_SAME_WORD.fullmatch(x) for x in words[max(0, i - 4):i]):
            return True
    return False


WEBMAIL = "__webmail__"  # "open email": the user's own web mail, decided from their account address
_MAIL_WORD = re.compile(r"\b(e-?mails?|mails?|inbox|mailbox)\b", re.I)


def webmail_url(address: str) -> str:
    domain = (address or "").rsplit("@", 1)[-1].lower()
    if domain in ("outlook.com", "hotmail.com", "live.com", "msn.com") or domain.startswith(("outlook.", "hotmail.", "live.")):
        return "https://outlook.live.com/mail"
    if domain.startswith("yahoo.") or domain in ("ymail.com", "rocketmail.com"):
        return "https://mail.yahoo.com"
    if domain in ("icloud.com", "me.com", "mac.com"):
        return "https://www.icloud.com/mail"
    if domain in ("proton.me", "protonmail.com"):
        return "https://mail.proton.me"
    return "https://mail.google.com"


def url_in(text: str) -> Optional[str]:
    """The site or address a browser request is about: a URL, a search, or a known site name.
    "email" / "inbox" gives WEBMAIL, to be replaced with the user's own web mail."""
    lowered = text.lower()
    explicit = _URL_RE.search(text)
    search = _SEARCH_RE.search(text)
    if explicit:
        return explicit.group(0).rstrip(".,!?")
    if search and _BROWSER_RE.sub("", search.group(1)).strip():
        term_text = _BROWSER_RE.sub("", search.group(1))
        term_text = re.sub(r"\b(on|in)\s+(this|that|the|my|same|last)\s+\w+$", "", term_text.strip(), flags=re.I)
        term = quote(term_text.strip(" ,.?!"), safe="")
        return (f"https://www.youtube.com/results?search_query={term}" if "youtube" in lowered
                else f"https://www.google.com/search?q={term}")
    # take the browser's own name out first: "Google Chrome" is not a request for google.com
    scan = _BROWSER_RE.sub(" ", lowered)
    for name in sorted(_SITES, key=len, reverse=True):
        if re.search(rf"\b{re.escape(name)}\b", scan):
            return _SITES[name]
    if _MAIL_WORD.search(scan) and not re.search(r"\b(send|write|compose|reply|draft|forward)\b", scan):
        return WEBMAIL
    return None


_FOLDER_REQUEST = re.compile(
    r"\b(?:send|give|share|zip|bring|get|transfer|copy)\b(?:\s+me)?(?:\s+(?:the|my|this|that|a))?\s+(?:whole\s+|entire\s+|full\s+)?"
    r"(?:folder|directory)\s+(?:named\s+|called\s+)?[\"\u201c']?([^\"\u201d']+?)[\"\u201d']?\s*(?:as\s+a\s+zip|zipped|to\s+me|here|in\s+(?:the\s+)?chat)?\s*$"
    r"|\b(?:send|give|share|zip|bring|get|transfer|copy)\b(?:\s+me)?(?:\s+(?:the|my|this|that|a))?\s+(?:whole\s+|entire\s+|full\s+)?[\"\u201c']?(.+?)[\"\u201d']?\s+(?:folder|directory)\b",
    re.I,
)


def _folder_of(text: str) -> str:
    if _EVERYWHERE.search(text):
        return "all"
    for name, rx in _FOLDER_WORDS:
        if re.search(rx, text, re.I):
            return name
    return "all"  # the whole PC (the user's folders and every other drive)


def _file_query(text: str) -> Optional[str]:
    quoted = _QUOTED.search(text)
    if quoted:
        return quoted.group(1).strip()
    named = _NAME_WITH_EXT.search(text)
    if named:
        # drop leading verbs/articles that the pattern may have swallowed ("send me zain cv.pdf")
        words = named.group(1).split()
        skip = {"find", "search", "for", "locate", "get", "send", "me", "fetch", "bring", "share", "show", "the", "this", "my", "a", "an", "file", "named", "called", "please"}
        while words and words[0].lower().strip(",") in skip:
            words.pop(0)
        return " ".join(words).strip() or None
    after = _AFTER_VERB.search(text.strip().rstrip("?.!"))
    if after:
        q = _FILLER_END.sub("", after.group(1)).strip(" ,.")
        q = re.sub(r"\b(file|files)\b", "", q, flags=re.I).strip()
        return q or None
    return None


def interpret(text: str) -> dict:
    text = (text or "").strip()
    if not text or len(text) > 400:
        return {"flow": None}

    browser = _BROWSER_RE.search(text)
    has_file_name = bool(_QUOTED.search(text) and _FILE_WORD.search(text)) or bool(_NAME_WITH_EXT.search(text))

    # ---- browser: "open chrome", "open youtube on firefox", "search lofi in edge"
    if browser and _OPEN_VERB.search(text) and not has_file_name:
        if profile_reference(text):
            return {"flow": None}  # a profile already in use: opened directly, nothing to choose
        key = _BROWSER_KEY[browser.group(1).lower()]
        url = url_in(text)
        label = _BROWSER_LABEL[key]
        return {
            "flow": "browser_profile", "browser": key, "url": url,
            "title": f"Looking up your {label} profiles...",
            "run": {"action": "browser_profiles", "params": {"browser": key}},
        }

    # ---- folder: "send me the Fyp folder", "zip my project folder", "give me folder invoices"
    folder = _FOLDER_REQUEST.search(text)
    if folder and not has_file_name:
        name = next((g for g in folder.groups() if g), "").strip(" .,!?\"'")
        name = re.sub(r"^(?:the|my|a|this|that)\s+", "", name, flags=re.I).strip()
        if 2 <= len(name) <= 60 and name.lower() not in ("a", "the", "my", "this", "that", "whole", "entire"):
            return {
                "flow": "find_folder", "query": name,
                "title": f"Looking for the folder \u201c{name}\u201d on your PC...",
                "run": {"action": "folder_search", "params": {"query": name}},
            }

    # ---- file: "find zain cv.pdf in downloads", "send me my resume pdf"
    if _FILE_VERB.search(text) and (has_file_name or _FILE_WORD.search(text)):
        query = _file_query(text)
        if query and len(query) >= 2:
            folder = _folder_of(text)
            where = {"main": "your main folders", "all": "your whole PC"}.get(folder, f"your {folder.capitalize()} folder")
            return {
                "flow": "find_file", "query": query, "folder": folder,
                "title": f"Searching {where} for “{query}”...",
                "run": {"action": "file_search", "params": {"query": query, "folder": folder}},
            }
    return {"flow": None}


class InterpretIn(BaseModel):
    text: str = Field(default="", max_length=1000)


@router.post("/interpret")
def interpret_request(body: InterpretIn, user: User = Depends(get_current_user)):
    return interpret(body.text)
