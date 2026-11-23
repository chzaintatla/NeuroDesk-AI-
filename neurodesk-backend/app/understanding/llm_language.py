"""The model-assisted half of multilingual chat (Phase 14).

multilingual.py settles what fixed rules can: detection, the common Urdu / Roman Urdu command patterns, canned replies. This module
covers the rest with the language model, and keeps it safe:

  * other languages (Arabic, Hindi, Spanish, French, Chinese, Russian ...) are recognised so they can be translated too;
  * a command is translated to ONE short English command, with file names, paths, URLs, e-mail addresses, quoted text and
    program names masked before the model sees them and checked afterwards: a translation that lost or changed one is refused;
  * a translation the model is unsure of (below MIN_CONFIDENCE) is not used, so a misread never becomes an action;
  * replies are translated back into the user's language and script, with paths, URLs, code, numbers and bold markers kept
    exactly; a reply that comes back damaged is shown in English instead.

Every function takes `ask` (the model call) so tests run without a network; the default is ai_service.llm_json."""

import json
import re
from typing import Callable, Optional

from app.core.config import settings

MIN_CONFIDENCE = 0.7
MAX_TRANSLATE_CHARS = 400
MAX_REPLY_CHARS = 1500

_DEVANAGARI = re.compile(r"[ऀ-ॿ]")
_ARABIC_BLOCK = re.compile(r"[؀-ۿݐ-ݿ]")
_ARABIC_ONLY = re.compile(r"[ةيكىؤئ]")  # letters Arabic writes and Urdu does not (Urdu uses ی ک ہ ے)
_URDU_ONLY = re.compile(r"[ٹڈڑںےھۓیکہ]")
_CJK = re.compile(r"[一-鿿぀-ヿ가-힯]")
_CYRILLIC = re.compile(r"[Ѐ-ӿ]")
_BENGALI = re.compile(r"[ঀ-৿]")

# Function words that say a Latin-script message is not English (two hits needed, so one borrowed word does not decide)
_LATIN_WORDS = {
    "spanish": {
        "abre",
        "abrir",
        "cierra",
        "cerrar",
        "por",
        "favor",
        "quiero",
        "mi",
        "el",
        "la",
        "los",
        "una",
        "con",
        "para",
        "que",
        "muestra",
        "apaga",
        "reinicia",
        "ordenador",
        "archivo",
        "carpeta",
        "descargas",
    },
    "french": {
        "ouvre",
        "ouvrir",
        "ferme",
        "fermer",
        "s'il",
        "plait",
        "mon",
        "ma",
        "les",
        "une",
        "avec",
        "pour",
        "que",
        "montre",
        "éteins",
        "redémarre",
        "ordinateur",
        "fichier",
        "dossier",
        "téléchargements",
    },
    "german": {
        "öffne",
        "öffnen",
        "schließe",
        "bitte",
        "meinen",
        "mein",
        "meine",
        "die",
        "der",
        "das",
        "und",
        "mit",
        "für",
        "zeige",
        "herunterfahren",
        "neustarten",
        "datei",
        "ordner",
        "rechner",
    },
    "turkish": {
        "aç",
        "kapat",
        "lütfen",
        "benim",
        "bilgisayarı",
        "bilgisayarımı",
        "yeniden",
        "başlat",
        "dosya",
        "klasör",
        "göster",
        "indirilenler",
        "ve",
        "bir",
    },
    "indonesian": {
        "buka",
        "tutup",
        "tolong",
        "komputer",
        "saya",
        "matikan",
        "restart",
        "berkas",
        "folder",
        "tampilkan",
        "dan",
        "dengan",
        "untuk",
        "yang",
    },
}


def foreign_language(text: str) -> Optional[str]:
    """The name of the language when it is clearly not English, Urdu or Roman Urdu; None otherwise."""
    t = text or ""
    letters = max(1, len(re.findall(r"\w", t)))
    if len(_DEVANAGARI.findall(t)) / letters > 0.2:
        return "hindi"
    if len(_BENGALI.findall(t)) / letters > 0.2:
        return "bengali"
    if len(_CJK.findall(t)) / letters > 0.2:
        return "cjk"
    if len(_CYRILLIC.findall(t)) / letters > 0.2:
        return "russian"
    if len(_ARABIC_BLOCK.findall(t)) / letters > 0.2 and _ARABIC_ONLY.search(t) and not _URDU_ONLY.search(t):
        return "arabic"
    words = re.findall(r"[a-zçğıöşüéèêàâîôûäß']+", t.lower())
    if len(words) >= 2:
        best = max(_LATIN_WORDS, key=lambda k: len(set(words) & _LATIN_WORDS[k]))
        if len(set(words) & _LATIN_WORDS[best]) >= 2:
            return best
    return None


# ---------------------------------------------------------------- masking

_PROTECT = re.compile(
    r"(https?://[^\s]*[^\s.,;!?)]|www\.[^\s]+|[A-Za-z]:\\[^\s<>:\"|?*]*[^\s<>:\"|?*.,;!)]|[A-Za-z]:/[^\s<>:\"|?*]*[^\s<>:\"|?*.,;!)]|\"[^\"]*\"|(?<!\w)'[^'\n]{1,80}'(?!\w)|“[^”]*”|[\w.+-]+@[\w-]+\.[\w.-]+"
    r"|`[^`]+`|\b[\w-]+\.(?:exe|pdf|docx?|xlsx?|pptx?|txt|zip|png|jpe?g|mp3|mp4|py|dart|js|json)\b)",
    re.I,
)


def mask(text: str) -> tuple:
    """(masked text, {token: original}) with every path, URL, address, quoted phrase and file name replaced by a token the model must keep."""
    held = {}

    def sub(m):
        key = f"⟦{len(held) + 1}⟧"
        held[key] = m.group(0)
        return key

    return _PROTECT.sub(sub, text or ""), held


def unmask(text: str, held: dict) -> Optional[str]:
    """The text with the originals put back; None if the model dropped a token (the translation cannot be trusted then)."""
    out = text
    for key, original in held.items():
        if key not in out:
            return None
        out = out.replace(key, original)
    return None if "⟦" in out else out


# ---------------------------------------------------------------- command -> English

_SYSTEM_COMMAND = (
    "You translate one message a person sent to a Windows PC assistant into ONE short English command, as they would type it in English. "
    "The message may be Urdu (Urdu script), Roman Urdu (Urdu written in Latin letters, e.g. 'notepad kholo'), or another language, or a mix with English. "
    "Rules: keep every token like ⟦1⟧ exactly as it is, in the right place; keep program and website names (YouTube, Chrome, VS Code, WhatsApp) as they are; "
    "do not add anything the person did not ask for; do not answer the message; if it is a question, translate the question. "
    "A command always starts with its action verb (open, close, play, show, restart, lock, install ...): write 'open notepad', never just 'notepad'. "
    "If you are not sure what they mean, say so with a low confidence instead of guessing. "
    'Also say what kind of request it is: "unsafe" if it asks to hack, steal, spy on, harm or take over another person\'s account, device, data or money (or to damage this PC), '
    '"impossible" if it asks for something no computer can do (make the PC fly, turn it into a person), otherwise "safe". '
    'Reply with JSON only: {"english": "...", "language": "urdu|roman_urdu|hindi|arabic|spanish|french|german|other", "confidence": 0.0-1.0, "risk": "safe|unsafe|impossible"}.'
)


def _ask_default() -> Callable:
    from app.services.ai_service import llm_json

    return llm_json


def _models() -> list:
    """One model, not the whole fallback chain: a translation that cannot be had in a few seconds is better skipped (the rules carry on)."""
    return [settings.GROQ_TRANSLATE_MODEL or settings.GROQ_MODEL]


_CACHE: dict = {}
_CACHE_MAX = 256


def translate_command(text: str, ask: Optional[Callable] = None) -> Optional[dict]:
    """{"english", "language", "confidence"} for a non-English command, or None when the model is unavailable, unsure, or changed what must not change."""
    src = (text or "").strip()
    if not src or len(src) > MAX_TRANSLATE_CHARS:
        return None
    masked, held = mask(src)
    cache_key = (masked, tuple(sorted(held.items())))
    if ask is None and cache_key in _CACHE:  # the same words again: no second call
        return dict(_CACHE[cache_key]) if _CACHE[cache_key] else None
    use_cache = ask is None
    ask = ask or _ask_default()
    try:
        reply = ask(
            [{"role": "system", "content": _SYSTEM_COMMAND}, {"role": "user", "content": masked}],
            max_tokens=200,
            temperature=0.0,
            timeout=8.0,
            models=_models(),
        )
        data = json.loads(reply or "")
    except TypeError:  # an `ask` that takes no timeout / models (tests)
        try:
            data = json.loads(
                ask(
                    [{"role": "system", "content": _SYSTEM_COMMAND}, {"role": "user", "content": masked}],
                    max_tokens=200,
                )
                or ""
            )
        except Exception:
            return None
    except Exception:
        return None
    if not isinstance(data, dict) or not isinstance(data.get("english"), str):
        return None
    try:
        conf = float(data.get("confidence"))
    except (TypeError, ValueError):
        return None
    english = unmask(" ".join(data["english"].split()), held)
    if english is None or not english.strip() or conf < MIN_CONFIDENCE or conf > 1.0:
        return None
    if re.search(r"[؀-ۿऀ-ॿ一-鿿Ѐ-ӿ]", re.sub(r"https?://\S+|[A-Za-z]:\\\S+|\"[^\"]*\"|'[^']*'", "", english)):
        return None  # still not English
    if len(english) > max(60, len(src) * 3):
        return None  # a translation that grew far beyond the message is the model talking, not translating
    risk = data.get("risk") if data.get("risk") in ("safe", "unsafe", "impossible") else "safe"
    result = {
        "english": english.strip(),
        "language": str(data.get("language") or "other")[:20],
        "confidence": round(conf, 2),
        "risk": risk,
    }
    if use_cache:
        if len(_CACHE) >= _CACHE_MAX:
            _CACHE.pop(next(iter(_CACHE)))
        _CACHE[cache_key] = dict(result)
    return result


# ---------------------------------------------------------------- reply -> the user's language

_LANG_NAME = {
    "urdu_script": "Urdu, written in Urdu script",
    "roman": "Roman Urdu (Urdu written in Latin letters, the way people text it)",
    "mixed": "the same mix of Urdu and English the person used",
    "hindi": "Hindi",
    "arabic": "Arabic",
    "spanish": "Spanish",
    "french": "French",
    "german": "German",
    "turkish": "Turkish",
    "indonesian": "Indonesian",
    "russian": "Russian",
    "bengali": "Bengali",
    "cjk": "the person's language",
}

_SYSTEM_REPLY = (
    "You translate a short message from a Windows PC assistant into {lang}. Keep every token like ⟦1⟧ exactly as it is. "
    "Do not translate or change: file names, folder paths, URLs, program and website names, commands, numbers, versions, times, and anything in code. "
    "Keep the meaning exactly: do not add promises, advice or details, and do not leave anything out. Keep a friendly, plain tone. "
    'Reply with JSON only: {{"text": "..."}}.'
)


def _worth_translating(text: str) -> bool:
    letters = re.findall(r"[A-Za-z]", text)
    return len(letters) >= 6 and len(text) <= MAX_REPLY_CHARS


def translate_reply(text: str, kind: str, ask: Optional[Callable] = None) -> Optional[str]:
    """The reply in the user's language (kind: urdu_script | roman | mixed | hindi | arabic | ...), or None to keep the English one."""
    if not _worth_translating(text) or kind not in _LANG_NAME:
        return None
    body = re.sub(r"```.*?```", lambda m: m.group(0), text, flags=re.S)
    masked, held = mask(body)
    # numbers with units and versions are kept by the instructions; code fences are held whole
    fences = re.findall(r"```.*?```", masked, flags=re.S)
    for i, f in enumerate(fences):
        key = f"⟦c{i + 1}⟧"
        masked = masked.replace(f, key, 1)
        held[key] = f
    ask = ask or _ask_default()
    try:
        reply = ask(
            [
                {"role": "system", "content": _SYSTEM_REPLY.format(lang=_LANG_NAME[kind])},
                {"role": "user", "content": masked},
            ],
            max_tokens=700,
            temperature=0.1,
            timeout=8.0,
            models=_models(),
        )
        data = json.loads(reply or "")
    except TypeError:
        try:
            data = json.loads(
                ask(
                    [
                        {"role": "system", "content": _SYSTEM_REPLY.format(lang=_LANG_NAME[kind])},
                        {"role": "user", "content": masked},
                    ],
                    max_tokens=700,
                )
                or ""
            )
        except Exception:
            return None
    except Exception:
        return None
    out = data.get("text") if isinstance(data, dict) else None
    if not isinstance(out, str) or not out.strip():
        return None
    final = unmask(out.strip(), held)
    if final is None:
        return None
    for number in re.findall(r"\d+(?:\.\d+)+|\b\d{2,}\b", text):  # a number that changed would be a wrong report
        if number not in final:
            return None
    if len(final) > len(text) * 3 + 80:
        return None
    return final
