"""File management on the user's PC, from the chat and from the visual file manager (both apps).

All of it runs on the PC through the agent's FileManagerService (`agent_type: file_op`), as ordinary tasks: the
permission engine decides (reading = files/list, changes = files/create|move|rename, delete = files/delete), the
task is saved, progress and the result come back live. Paths from the phone or the chat are only references:
the agent checks every one again before touching anything.

Chat (deterministic, so it never guesses):
  "show my drives"                  → drive list, with buttons
  "open D drive" / "open D:"        → that drive's top folder
  "open Projects"                   → a folder in the folder shown last (or a full path)
  "find my resume pdf" / "find all pdf files about invoices in Documents" / "show files modified yesterday"
  "send the second one" / "send this" / "send this folder (as a zip)" / "send Resume.pdf"
  "compress its parent folder" / "zip this folder"
  "create a new folder called Invoices" / "copy this file to Backup" / "move it to D:\\Old" / "rename it to cv.pdf"
  "delete this file" (asks first; goes to the Recycle Bin) / "extract this zip"
The chat remembers the folder shown last, the last search results and the last selected item (checked again on
the PC before use). Several matches → it asks which one.
"""

import json
import re
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, Conversation, Message, User

# op -> (permission action, read-only?)
OPS = {
    "list_drives": ("list", True),
    "list_directory": ("list", True),
    "details": ("read", True),
    "search": ("search", True),
    "search_folders": ("search", True),
    "verify_zip": ("read", True),
    "open": ("open", False),
    "create_folder": ("create", False),
    "copy": ("copy", False),
    "move": ("move", False),
    "rename": ("rename", False),
    "delete": ("delete", False),
    "zip": ("create", False),
    "extract": ("create", False),
    "send": ("read", False),
}

_ORD = {
    "first": 1,
    "second": 2,
    "third": 3,
    "fourth": 4,
    "fifth": 5,
    "sixth": 6,
    "seventh": 7,
    "eighth": 8,
    "ninth": 9,
    "tenth": 10,
    "last": -1,
}
_PATH = re.compile(r"[A-Za-z]:\\[^\"<>|?*\n]*")
DRIVES = re.compile(
    r"^\s*(?:please\s+)?(?:show|list|open)\s+(?:me\s+)?(?:my\s+|the\s+)?(?:drives|disks|this\s+pc|my\s+computer)\s*[.!?]*\s*$",
    re.I,
)
OPEN_DRIVE = re.compile(
    r"^\s*(?:please\s+)?(?:open|show|browse)\s+(?:the\s+|my\s+)?(?:([A-Za-z])\s*:?\s+drive|drive\s+([A-Za-z]):?|([A-Za-z]):\\?)\s*[.!]*\s*$",
    re.I,
)
OPEN_FOLDER = re.compile(
    r"^\s*(?:please\s+)?(?:open|show|browse|go\s+(?:in)?to)\s+(?:(?:the\s+)?(?:folders?|files?)\s+(?:inside|in)\s+)?(?:the\s+|my\s+)?(?P<name>.+?)(?:\s+folder)?(?P<explorer>\s+in\s+(?:file\s+)?explorer)?\s*[.!]*\s*$",
    re.I,
)
FIND = re.compile(
    r"^\s*(?:please\s+)?(?:find|search\s+(?:for)?|look\s+for|locate)\s+(?:all\s+)?(?:my\s+|the\s+)?(?P<what>.+?)\s*[.!?]*\s*$",
    re.I,
)
MODIFIED = re.compile(
    r"\b(?:files?\s+)?(?:modified|changed|edited)\s+(today|yesterday|this\s+week|(\d{4}-\d{2}-\d{2}))\b", re.I
)
SEND = re.compile(
    r"^\s*(?:please\s+)?(?:send|attach|share)\s+(?:me\s+)?(?P<what>.+?)(?:\s+(?:in|to|into)\s+(?:the\s+)?chat)?(?P<zip>\s+as\s+(?:a\s+)?zip(?:\s+file)?)?\s*[.!]*\s*$",
    re.I,
)
ZIP = re.compile(
    r"^\s*(?:please\s+)?(?:compress|zip)\s+(?P<what>.+?)(?:\s+(?:into|to|as)\s+(?:a\s+)?zip(?:\s+file)?)?\s*[.!]*\s*$",
    re.I,
)
CREATE = re.compile(
    r"^\s*(?:please\s+)?(?:create|make|add)\s+(?:a\s+)?(?:new\s+)?folder\s+(?:called|named)?\s*[\"']?(?P<name>[^\"']+?)[\"']?(?:\s+in\s+(?P<where>.+?))?\s*[.!]*\s*$",
    re.I,
)
COPY_MOVE = re.compile(
    r"^\s*(?:please\s+)?(?P<op>copy|move)\s+(?P<what>.+?)\s+(?:to|into)\s+(?:the\s+)?(?P<dest>.+?)(?:\s+folder)?\s*[.!]*\s*$",
    re.I,
)
RENAME = re.compile(
    r"^\s*(?:please\s+)?rename\s+(?P<what>.+?)\s+(?:to|as)\s+[\"']?(?P<name>[^\"']+?)[\"']?\s*[.!]*\s*$", re.I
)
DELETE = re.compile(r"^\s*(?:please\s+)?(?:delete|remove|trash|bin)\s+(?P<what>.+?)\s*[.!]*\s*$", re.I)
EXTRACT = re.compile(
    r"^\s*(?:please\s+)?(?:extract|unzip|unpack)\s+(?P<what>.+?)(?:\s+(?:into|to)\s+(?:a\s+)?(?:new\s+)?folder)?\s*[.!]*\s*$",
    re.I,
)
SELECT = re.compile(r"^\s*(?:please\s+)?(?:select|pick|choose)\s+(?P<what>.+?)\s*[.!]*\s*$", re.I)
YES_DELETE = re.compile(r"^\s*(?:yes[,.!]?\s*)?(?:delete\s+it|go\s+ahead|confirm|yes)\s*[.!]*\s*$", re.I)
_THIS = re.compile(
    r"^(?:it|this|that|these|those|the\s+same|this\s+(?:one|file|folder|item|zip)|that\s+(?:one|file|folder|item|zip)|the\s+(?:selected|chosen)\s+(?:one|file|folder|items?)|(?:the\s+)?selection)$",
    re.I,
)
_REF = re.compile(
    r"^(?:the\s+)?(?:\d+(?:st|nd|rd|th)?|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last)(?:\s+(?:one|file|folder|result|item))?$",
    re.I,
)
_PARENT = re.compile(r"^(?:its|the|this|that)\s+parent(?:\s+folder)?$", re.I)
_FILE_WORDS = re.compile(
    r"\b(pdf|docx?|xlsx?|pptx?|txt|csv|zip|png|jpe?g|mp4|mp3|files?|resume|cv|invoices?|photos?|images?)\b", re.I
)
_EXT_WORDS = {
    "pdf": "pdf",
    "pdfs": "pdf",
    "word": "doc docx",
    "excel": "xls xlsx",
    "spreadsheet": "xls xlsx csv",
    "powerpoint": "ppt pptx",
    "image": "png jpg jpeg gif webp",
    "images": "png jpg jpeg gif webp",
    "photo": "png jpg jpeg heic",
    "photos": "png jpg jpeg heic",
    "zip": "zip",
    "video": "mp4 mkv mov avi",
    "videos": "mp4 mkv mov avi",
    "text": "txt md",
}
_FILLER = {
    "file",
    "files",
    "my",
    "the",
    "a",
    "an",
    "all",
    "related",
    "to",
    "about",
    "for",
    "named",
    "called",
    "document",
    "documents",
    "of",
}


# ---------------------------------------------------------------- context kept in the chat


def _metas(db: Session, conv: Conversation, kinds: tuple, limit: int = 60):
    for m in (
        db.query(Message)
        .filter(Message.conversation_id == conv.id, Message.role == "assistant", Message.meta.isnot(None))
        .order_by(Message.id.desc())
        .limit(limit)
    ):
        try:
            meta = json.loads(m.meta)
        except ValueError:
            continue
        if meta.get("kind") in kinds:
            yield m, meta


def _latest(db, conv, *kinds) -> Optional[dict]:
    return next((meta for _, meta in _metas(db, conv, kinds)), None)


def _current_folder(db, conv) -> Optional[str]:
    view = _latest(db, conv, "file_view")
    return view.get("path") if view else None


def _listed(db, conv) -> list:
    """The items of whatever was shown last: a folder's contents or search results (numbered from 1)."""
    meta = _latest(db, conv, "file_view", "file_results")
    return (meta or {}).get("items") or []


def _selection(db, conv) -> list:
    meta = _latest(db, conv, "file_selection")
    return (meta or {}).get("items") or []


def resolve_target(db, conv, phrase: str) -> tuple:
    """(items, problem). Items are [{name, path, kind}] the phrase points at; problem is a question to ask."""
    phrase = (phrase or "").strip().strip("\"'").rstrip(".")
    if not phrase:
        return [], "Which file or folder?"
    path = _PATH.match(phrase)
    if path and path.group(0).strip() == phrase:
        p = phrase.rstrip("\\") or phrase
        return [{"name": p.rsplit("\\", 1)[-1] or p, "path": phrase, "kind": "unknown"}], None
    if _THIS.match(phrase):
        sel = _selection(db, conv)
        if sel:
            return sel, None
        listed = _listed(db, conv)
        if len(listed) == 1:
            return listed, None
        return [], 'Which one? Select it first (e.g. "select the second one") or give its name.'
    if _PARENT.match(phrase):
        sel = _selection(db, conv)
        if len(sel) != 1:
            return [], "Parent of which item? Select one first."
        parent = sel[0]["path"].rstrip("\\").rsplit("\\", 1)[0]
        parent = parent + "\\" if len(parent) == 2 else parent
        return [{"name": parent.rsplit("\\", 1)[-1] or parent, "path": parent, "kind": "folder"}], None
    listed = _listed(db, conv)
    m = re.match(
        r"^(?:the\s+)?(?:(\d+)(?:st|nd|rd|th)?|(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last))(?:\s+(?:one|file|folder|result|item))?$|^(?:number|no\.?|#)\s*(\d+)$|^\[(\d+)\]$",
        phrase,
        re.I,
    )
    if m:
        if not listed:
            return [], "Nothing is listed yet. Show a folder or search first."
        n = int(m.group(1) or m.group(3) or m.group(4) or 0) or _ORD[m.group(2).lower()]
        if n == -1:
            return [listed[-1]], None
        if 1 <= n <= len(listed):
            return [listed[n - 1]], None
        return [], f"There are only {len(listed)} items listed."
    name = re.sub(r"^(?:the|my)\s+", "", phrase, flags=re.I).lower()
    name = re.sub(r"\s+(?:file|folder)$", "", name)
    exact = [i for i in listed if i["name"].lower() == name]
    if exact:
        return exact, None
    words = [w for w in re.split(r"\s+", name) if w and w not in _FILLER]
    fuzzy = [i for i in listed if words and all(w in i["name"].lower() for w in words)]
    if len(fuzzy) == 1:
        return fuzzy, None
    if len(fuzzy) > 1:
        return fuzzy, "several"
    return [], None


# ---------------------------------------------------------------- dispatch


async def dispatch(
    db: Session,
    user: User,
    device_id: int,
    conv: Optional[Conversation],
    op: str,
    args: dict,
    label: str,
    purpose: Optional[dict] = None,
    source: str = "mobile",
) -> Command:
    from app.services.dispatch_service import create_and_dispatch  # here: dispatch imports conversation services

    action, _ = OPS[op]
    plan = {
        "agent_type": "file_op",
        "tool": "file",
        "action": action,
        "op": op,
        "args": args,
        "target": label,
        "purpose": {**(purpose or {}), "op": op},
    }
    return await create_and_dispatch(db, user, device_id, label, plan, source, conv.id if conv else None)


async def _say(db, user, device_id, conv, text, options=None, plan=None, meta=None):
    from app.services.email_chat import _say as say

    return await say(db, user, device_id, conv, text, meta=meta, plan=plan, options=options)


async def _remember_selection(db, user_id, conv, items: list) -> None:
    from app.services import conversation_service

    msg = conversation_service.add_message(
        db,
        conv,
        "assistant",
        "Selected: " + ", ".join(i["name"] for i in items[:10]),
        "text",
        None,
        {"kind": "file_selection", "items": items[:50]},
    )
    await conversation_service.push_message(db, user_id, msg)


# ---------------------------------------------------------------- the chat

# "open the file manager", "open downloads in C drive": the PC's own storage, shown in the chat as the same view the Files tool has
# (drives and usual folders), not an app that is "already open" and not the browser's downloads page.
_BROWSERISH = re.compile(
    r"\b(?:chrome|edge|firefox|brave|opera|browser|tabs?|website|site|youtube|google|gmail|url|link)\b", re.I
)
_POLITE = r"(?:please\s+)?"
_VERB = r"(?:open|show|launch|start|browse|go\s+to|get)"
_URDU_TAIL = r"(?:\s+(?:kholo|karo|kar\s+do|kardo|dikhao|dikha\s+do|dikhado))?"
FM_OPEN = re.compile(
    rf"^\s*{_POLITE}(?:{_VERB}\s+(?:me\s+)?)?(?:the\s+|my\s+)?(?:file\s*manager|file\s*explorer|windows\s*explorer|explorer|local\s+storage|my\s+files|storage)"
    rf"{_URDU_TAIL}\s*(?:please)?[.!?]*\s*$|^\s*{_POLITE}{_VERB}\s+(?:the\s+|my\s+)?files?{_URDU_TAIL}\s*[.!?]*\s*$",
    re.I,
)
_PLACE_WORDS = r"downloads?|documents?|desktop|pictures?|photos|music|videos?"
_PLACE = {
    "download": "Downloads",
    "document": "Documents",
    "desktop": "Desktop",
    "picture": "Pictures",
    "photo": "Pictures",
    "music": "Music",
    "video": "Videos",
}
PLACE_OPEN = re.compile(
    rf"^\s*{_POLITE}{_VERB}\s+(?:me\s+)?(?:(?:the\s+|my\s+)?(?P<d1>[A-Za-z])\s*:?\s*drive(?:'s|s)?\s+)?(?:the\s+|my\s+)?(?P<place>{_PLACE_WORDS})(?:\s+folder)?"
    rf"(?:\s+(?:in|on|inside|from|of|within)\s+(?:the\s+|my\s+)?(?:(?P<d2>[A-Za-z])\s*:?\s*drive|file\s*(?:manager|explorer)|explorer|local\s+storage))?{_URDU_TAIL}\s*[.!?]*\s*$",
    re.I,
)


async def handle_manager(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str
) -> Optional[Command]:
    """The file manager asked for by name, or a usual folder (optionally "in C drive"). Runs before the browser and app handlers, which
    would otherwise take "open downloads" (a browser is in use in this chat) or "open file manager" (the app is already open)."""
    if conv is None or device_id is None or _BROWSERISH.search(text):
        return None
    if FM_OPEN.match(text):
        return await dispatch(
            db, user, device_id, conv, "list_drives", {}, "Open the file manager", {"kind": "drives"}, source
        )
    m = PLACE_OPEN.match(text)
    if m:
        name = _PLACE[re.sub(r"s$", "", m.group("place").lower())]
        letter = (m.group("d1") or m.group("d2") or "").upper()
        # the usual folders live under the user's profile (normally C:); on another drive the folder of that name is looked for
        path = f"~\\{name}" if letter in ("", "C") else f"{letter}:\\{name}"
        return await dispatch(
            db, user, device_id, conv, "list_directory", {"path": path}, f"Open {name}", {"kind": "view"}, source
        )
    return None


async def handle(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str
) -> Optional[Command]:
    if conv is None or device_id is None:
        return None

    pending = _latest(db, conv, "file_confirm")
    if pending and not pending.get("done") and YES_DELETE.match(text):
        return await _confirmed(db, user, device_id, conv, pending, source)

    answered = await _answer_choice(db, user, device_id, text, conv, source)
    if answered is not None:
        return answered

    if DRIVES.match(text):
        return await dispatch(
            db, user, device_id, conv, "list_drives", {}, "Show the PC's drives", {"kind": "drives"}, source
        )

    m = OPEN_DRIVE.match(text)
    if m:
        letter = (m.group(1) or m.group(2) or m.group(3)).upper()
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            "list_directory",
            {"path": f"{letter}:\\"},
            f"Open the {letter}: drive",
            {"kind": "view"},
            source,
        )

    in_files = bool(_latest(db, conv, "file_view", "file_results", "file_selection", "file_drives"))

    m = CREATE.match(text)
    if m:
        where = m.group("where")
        parent = (
            _PATH.match(where.strip()).group(0) if where and _PATH.match(where.strip()) else _current_folder(db, conv)
        )
        if not parent:
            return await _say(db, user, device_id, conv, "In which folder? Open it first or give its full path.")
        name = m.group("name").strip()
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            "create_folder",
            {"parent": parent, "name": name},
            f"Create the folder {name}",
            {"kind": "change"},
            source,
        )

    m = SEND.match(text)
    if m and (
        in_files
        or _PATH.search(text)
        or _FILE_WORDS.search(text)
        or re.search(r"\bfolder\b", text, re.I)
        or _REF.match(m.group("what").strip())
    ):
        return await _send(db, user, device_id, conv, m.group("what"), bool(m.group("zip")), source)

    m = ZIP.match(text)
    if m and (in_files or _PATH.search(text)):
        items, problem = resolve_target(db, conv, m.group("what"))
        if problem or len(items) != 1:
            return await _ask_or_none(db, user, device_id, conv, items, problem, "zip")
        it = items[0]
        parent = it["path"].rstrip("\\").rsplit("\\", 1)[0]
        parent = parent + "\\" if len(parent) == 2 else parent  # "D:" -> "D:\\"
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            "zip",
            {"path": it["path"], "destination": parent},
            f"Zip {it['name']}",
            {"kind": "change"},
            source,
        )

    m = COPY_MOVE.match(text)
    if m and in_files:
        items, problem = resolve_target(db, conv, m.group("what"))
        if problem or len(items) != 1:
            return await _ask_or_none(db, user, device_id, conv, items, problem, m.group("op").lower())
        dest = m.group("dest").strip()
        if not _PATH.match(dest):
            found, _ = resolve_target(db, conv, dest)
            folders = [f for f in found if f.get("kind") in ("folder", "unknown")]
            if len(folders) != 1:
                return await _say(
                    db,
                    user,
                    device_id,
                    conv,
                    f'Which folder is "{dest}"? Give its full path (e.g. D:\\Backup) or open the folder that contains it.',
                )
            dest = folders[0]["path"]
        op = m.group("op").lower()
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            op,
            {"source": items[0]["path"], "destination": dest},
            f"{op.title()} {items[0]['name']} to {dest}",
            {"kind": "change"},
            source,
        )

    m = RENAME.match(text)
    if m and in_files:
        items, problem = resolve_target(db, conv, m.group("what"))
        if problem or len(items) != 1:
            return await _ask_or_none(db, user, device_id, conv, items, problem, "rename")
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            "rename",
            {"path": items[0]["path"], "name": m.group("name").strip()},
            f"Rename {items[0]['name']} to {m.group('name').strip()}",
            {"kind": "change"},
            source,
        )

    m = DELETE.match(text)
    if m and in_files:
        items, problem = resolve_target(db, conv, m.group("what"))
        if problem or len(items) != 1:
            return await _ask_or_none(db, user, device_id, conv, items, problem, "delete")
        it = items[0]
        return await _say(
            db,
            user,
            device_id,
            conv,
            f"Delete **{it['name']}** ({it['path']})? It goes to the Recycle Bin on the PC, so it can be restored there. "
            "Say **yes, delete it** to go ahead.",
            meta={"kind": "file_confirm", "op": "delete", "item": it},
        )

    m = EXTRACT.match(text)
    if m and (in_files or _PATH.search(text)):
        items, problem = resolve_target(db, conv, m.group("what"))
        if problem or len(items) != 1:
            return await _ask_or_none(db, user, device_id, conv, items, problem, "extract")
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            "extract",
            {"path": items[0]["path"]},
            f"Extract {items[0]['name']}",
            {"kind": "change"},
            source,
        )

    m = SELECT.match(text)
    if m and in_files:
        items, problem = resolve_target(db, conv, m.group("what"))
        if problem == "several":
            return await _ask(db, user, device_id, conv, items, "select")
        if problem or not items:
            return await _say(db, user, device_id, conv, problem or "I couldn't find that in the list.")
        await _remember_selection(db, user.id, conv, items)
        return await _say(db, user, device_id, conv, _offer(items))

    mod = MODIFIED.search(text)
    m = FIND.match(text)
    if (m and (_FILE_WORDS.search(text) or in_files)) or (mod and re.match(r"^\s*(?:show|list|find)\b", text, re.I)):
        return await _search(db, user, device_id, conv, (m.group("what") if m else text), mod, source)

    m = OPEN_FOLDER.match(text)
    if m:
        name = m.group("name").strip()
        if _PATH.match(name) or in_files:
            items, problem = resolve_target(db, conv, name)
            if problem == "several":
                return await _ask(db, user, device_id, conv, items, "open")
            if items:
                it = items[0]
                if m.group("explorer"):
                    return await dispatch(
                        db,
                        user,
                        device_id,
                        conv,
                        "open",
                        {"path": it["path"]},
                        f"Open {it['name']} on the PC",
                        {"kind": "change"},
                        source,
                    )
                if it.get("kind") == "file":
                    return await dispatch(
                        db,
                        user,
                        device_id,
                        conv,
                        "open",
                        {"path": it["path"]},
                        f"Open {it['name']}",
                        {"kind": "change"},
                        source,
                    )
                return await dispatch(
                    db,
                    user,
                    device_id,
                    conv,
                    "list_directory",
                    {"path": it["path"]},
                    f"Open {it['name']}",
                    {"kind": "view"},
                    source,
                )
    return None


def _offer(items: list) -> str:
    if len(items) == 1 and items[0].get("kind") == "folder":
        return (
            f"Selected the folder **{items[0]['name']}**. Would you like to open it or send it as a ZIP? "
            'Say "open it", "send it as a zip", "zip it", "rename it to …", "copy it to …" or "delete it".'
        )
    if len(items) == 1:
        return (
            f'Selected **{items[0]["name"]}**. Say "send it" to put it in this chat, or "open it", "rename it to …", '
            '"copy it to …", "move it to …" or "delete it".'
        )
    return f'Selected {len(items)} items. Say "send them" to put them in this chat.'


async def _ask(db, user, device_id, conv, items, action):
    options = [f"{i + 1}. {it['name']} — {it['path']}" for i, it in enumerate(items[:10])]
    return await _say(
        db,
        user,
        device_id,
        conv,
        "More than one item matches. Which one?",
        options=options,
        plan={"type": "file_choice", "tool": "file", "action": "ask", "choices": items[:10], "next": action},
    )


async def _ask_or_none(db, user, device_id, conv, items, problem, action):
    if problem == "several":
        return await _ask(db, user, device_id, conv, items, action)
    return await _say(
        db, user, device_id, conv, problem or "I couldn't find that in what's listed. Give its name or full path."
    )


async def _answer_choice(db, user, device_id, text, conv, source) -> Optional[Command]:
    pending = (
        db.query(Command)
        .filter(Command.conversation_id == conv.id, Command.status == "clarification_needed")
        .order_by(Command.id.desc())
        .first()
    )
    if pending is None:
        return None
    try:
        plan = json.loads(pending.execution_plan or "{}")
    except ValueError:
        return None
    if plan.get("type") != "file_choice":
        return None
    choices = plan.get("choices") or []
    m = re.match(
        r"^\s*(?:the\s+)?(\d+)\b|^\s*(?:the\s+)?(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)\b",
        text,
        re.I,
    )
    idx = int(m.group(1)) if m and m.group(1) else (_ORD[m.group(2).lower()] if m else 0)
    if not 1 <= idx <= len(choices):
        pending.status = "cancelled"
        db.commit()
        return None
    pending.status = "completed"
    db.commit()
    it = choices[idx - 1]
    await _remember_selection(db, user.id, conv, [it])
    action = plan.get("next")
    if action == "open_or_zip":
        action = "open" if idx == 1 else "sendzip"
    if action in ("send", "sendzip"):
        return await _send(db, user, device_id, conv, "this", action == "sendzip", source)
    if action == "open":
        op = "list_directory" if it.get("kind") != "file" else "open"
        return await dispatch(
            db,
            user,
            device_id,
            conv,
            op,
            {"path": it["path"]},
            f"Open {it['name']}",
            {"kind": "view" if op == "list_directory" else "change"},
            source,
        )
    return await _say(db, user, device_id, conv, _offer([it]))


async def _send(db, user, device_id, conv, what: str, as_zip: bool, source: str):
    phrase = re.sub(r"\s+(?:file|files|folder)$", "", what.strip(), flags=re.I)
    phrase = (
        "this"
        if re.fullmatch(r"(?:them|these|those|all|everything|the\s+selected(?:\s+items)?)", phrase, re.I)
        else phrase
    )
    items, problem = resolve_target(db, conv, phrase)
    if problem == "several":
        return await _ask(db, user, device_id, conv, items, "sendzip" if as_zip else "send")
    if not items:
        if problem:
            return await _say(db, user, device_id, conv, problem)
        # not in what is listed: look for it, then send it if exactly one thing matches (else ask which)
        if re.search(r"\bfolder\b", what, re.I):
            name = re.sub(
                r"^(?:the|my|a)\s+|\s+folder$", "", re.sub(r"\s+folder$", "", what.strip(), flags=re.I), flags=re.I
            ).strip()
            return await dispatch(
                db,
                user,
                device_id,
                conv,
                "search_folders",
                {"root": _current_folder(db, conv) or "~", "name": name, "max": 20},
                f"Find the folder {name}",
                {"kind": "results", "then": "sendzip", "scope_default": not _current_folder(db, conv)},
                source,
            )
        return await _search(db, user, device_id, conv, what, None, source, then="send")
    if len(items) > 1:
        cmd = None
        for it in items[:10]:
            cmd = await dispatch(
                db,
                user,
                device_id,
                conv,
                "send",
                {"path": it["path"]},
                f"Send {it['name']} to the chat",
                {"kind": "send", "item": it},
                source,
            )
        return cmd
    it = items[0]
    if it.get("kind") == "folder" and not as_zip and not re.search(r"\bfolder\b", what, re.I):
        await _remember_selection(db, user.id, conv, [it])
        return await _say(
            db,
            user,
            device_id,
            conv,
            f"**{it['name']}** is a folder. Would you like to open it or send it as a ZIP?",
            options=[f"1. Open {it['name']}", f"2. Send {it['name']} as a ZIP"],
            plan={"type": "file_choice", "tool": "file", "action": "ask", "choices": [it, it], "next": "open_or_zip"},
        )
    label = f"Send {it['name']}" + (" as a ZIP" if it.get("kind") == "folder" else "") + " to the chat"
    return await dispatch(
        db, user, device_id, conv, "send", {"path": it["path"]}, label, {"kind": "send", "item": it}, source
    )


async def _search(db, user, device_id, conv, what: str, mod, source, then: Optional[str] = None):
    words = what
    inside = re.search(
        r"\s+(?:inside|in|under|on)\s+(?:my\s+|the\s+)?(?P<where>[A-Za-z]:\\[^\"<>|?*\n]*|[A-Za-z]\s+drive|[\w .()-]+?)(?:\s+folder)?\s*$",
        words,
        re.I,
    )
    root = None
    if inside:
        where = inside.group("where").strip()
        words = words[: inside.start()]
        drive = re.match(r"^([A-Za-z])\s+drive$", where, re.I)
        if drive:
            root = f"{drive.group(1).upper()}:\\"
        elif _PATH.match(where):
            root = where
        else:
            found, _ = resolve_target(db, conv, where)
            folders = [f for f in found if f.get("kind") != "file"]
            if len(folders) == 1:
                root = folders[0]["path"]
            else:
                root = {
                    "documents": "~\\Documents",
                    "desktop": "~\\Desktop",
                    "downloads": "~\\Downloads",
                    "pictures": "~\\Pictures",
                }.get(where.lower())
                if root is None:
                    return await _say(
                        db,
                        user,
                        device_id,
                        conv,
                        f'Where is "{where}"? Give its full path or open the folder that contains it.',
                    )
    root = root or _current_folder(db, conv) or "~"
    modified = ""
    if mod:
        modified = mod.group(2) or {"today": "today", "yesterday": "yesterday"}.get(mod.group(1).lower(), "week")
        words = MODIFIED.sub("", words)
    lowered = words.lower()
    ext = " ".join(sorted({v for k, v in _EXT_WORDS.items() if re.search(rf"\b{k}\b", lowered)}))
    name_words = [
        w
        for w in re.findall(r"[\w.-]+", lowered)
        if w not in _FILLER and w not in _EXT_WORDS and w not in ("show", "list", "find", "everything")
    ]
    where_text = "your user folders" if root == "~" else root
    label = f"Find {' '.join(name_words) or 'files'}{' (' + ext + ')' if ext else ''} in {where_text}"
    return await dispatch(
        db,
        user,
        device_id,
        conv,
        "search",
        {"root": root, "name": " ".join(name_words), "ext": ext, "modified": modified, "max": 50},
        label,
        {"kind": "results", "scope_default": root == "~", "then": then},
        source,
    )


async def _confirmed(db, user, device_id, conv, pending: dict, source: str):
    for m, meta in _metas(db, conv, ("file_confirm",)):
        meta["done"] = True
        m.meta = json.dumps(meta)
        db.commit()
        break
    it = pending["item"]
    return await dispatch(
        db,
        user,
        device_id,
        conv,
        "delete",
        {"path": it["path"]},
        f"Delete {it['name']} (to the Recycle Bin)",
        {"kind": "change"},
        source,
    )


# ---------------------------------------------------------------- results from the PC


def _size(n) -> str:
    if n is None:
        return ""
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024


async def on_result(db: Session, command: Command, status: str, output: str) -> bool:
    from app.services.email_chat import _result_message

    try:
        plan = json.loads(command.execution_plan or "{}")
    except ValueError:
        return False
    if plan.get("agent_type") != "file_op" or status not in ("completed", "failed"):
        return False
    if not command.conversation_id:
        return True  # the visual file manager reads the result itself (GET /commands/{id}/result); nothing to post
    try:
        data = json.loads(output or "{}")
    except ValueError:
        data = {"ok": False, "error": (output or "No answer from the PC.")[:300]}
    purpose = plan.get("purpose") or {}
    op = purpose.get("op") or plan.get("op")
    if not data.get("ok"):
        text = str(data.get("error") or "It did not work.")[:600]
        if data.get("code") == "agent_unavailable":
            text += "\n\nStart NeuroDesk on that PC (the desktop app starts the agent)."
        await _result_message(db, command.user_id, command, "failed", text, {"error_code": data.get("code")})
        return True

    if op == "list_drives":
        lines, items = ["**This PC**"], []
        for d in data.get("drives") or []:
            label = f"{d.get('label') or 'Local Disk'} ({d['letter']})"
            space = f" — {_size(d.get('free'))} free of {_size(d.get('total'))}" if d.get("total") else ""
            lines.append(f"- {label}{space}" + ("" if d.get("available") else " (not available)"))
            items.append({"name": label, "path": d["path"], "kind": "folder"})
        for p in data.get("places") or []:
            items.append({"name": p["name"], "path": p["path"], "kind": "folder"})
        if data.get("places"):
            lines.append("\n**Folders:** " + ", ".join(p["name"] for p in data["places"]))
        lines.append('\nSay "open D drive", "open Documents", or "find my resume pdf".')
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            "\n".join(lines),
            {"kind": "file_view", "path": None, "items": items},
        )
        return True

    if op == "list_directory":
        items = [{"name": i["name"], "path": i["path"], "kind": i.get("kind")} for i in (data.get("items") or [])]
        lines = [f"**{data.get('path')}** — {data.get('total', len(items))} items"]
        for n, i in enumerate((data.get("items") or [])[:40], 1):
            icon = "📁" if i.get("kind") == "folder" else "📄"
            lines.append(
                f"{n}. {icon} {i['name']}" + (f" — {_size(i.get('size'))}" if i.get("size") is not None else "")
            )
        if len(items) > 40:
            lines.append(f"… and {len(items) - 40} more (open File Management to see them all).")
        if not items:
            lines.append("This folder is empty.")
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            "\n".join(lines),
            {"kind": "file_view", "path": data.get("path"), "parent": data.get("parent"), "items": items},
        )
        return True

    if op in ("search", "search_folders"):
        results = data.get("results") or []
        items = [{"name": r["name"], "path": r["path"], "kind": r.get("kind")} for r in results]
        if not results:
            text = f"Nothing found in {data.get('root')}."
        else:
            text = "\n".join(
                [f"Found {len(results)} in {data.get('root')}:"]
                + [
                    f"{n}. {r['name']} — {r['path']} — {_size(r.get('size'))}, {str(r.get('modified', ''))[:16].replace('T', ' ')}"
                    for n, r in enumerate(results[:30], 1)
                ]
            )
            text += '\n\nSay "send the first one", "select the 2nd" or "open its folder".'
        if not data.get("complete"):
            text += "\n\n_The search stopped at its limit, so there may be more. Narrow it down (a folder, a name or a type)._"
        if purpose.get("scope_default"):
            text += '\n\n_I looked in your user folders (Desktop, Documents, Downloads…). Say "search in D drive" to look elsewhere._'
        then = purpose.get("then")
        if then and len(items) == 1:
            text = f"Found {items[0]['path']}."  # exactly one match: sent straight away
        elif then and items:
            text += '\n\nWhich one should I send? Say "send the first one" (or its number).'
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            text,
            {"kind": "file_results", "root": data.get("root"), "items": items},
        )
        if then and len(items) == 1:
            user = db.query(User).filter(User.id == command.user_id).first()
            conv = db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
            it = items[0]
            await _remember_selection(db, command.user_id, conv, [it])
            await dispatch(
                db,
                user,
                command.device_id,
                conv,
                "send",
                {"path": it["path"]},
                f"Send {it['name']}" + (" as a ZIP" if it.get("kind") == "folder" else "") + " to the chat",
                {"kind": "send", "item": it},
            )
        return True

    if op == "send":
        zip_info = data.get("zip")
        text = f"Here is **{data['name']}** ({_size(data.get('size'))})."
        if zip_info:
            text = (
                f"Here is **{data['name']}** — a ZIP of {zip_info.get('source')} with {zip_info.get('files')} files ({_size(data.get('size'))}), "
                "checked after it was made. The original folder was not changed."
            )
            if zip_info.get("skipped_count"):
                text += f"\n\n{zip_info['skipped_count']} file(s) could not be read and were left out: " + ", ".join(
                    s["path"].rsplit("\\", 1)[-1] for s in zip_info.get("skipped", [])[:10]
                )
        await _result_message(
            db,
            command.user_id,
            command,
            "completed",
            text,
            {
                "kind": "file_sent",
                "file_id": data["file_id"],
                "file_name": data["name"],
                "size": data.get("size"),
                "sha256": data.get("sha256"),
            },
        )
        return True

    summaries = {
        "create_folder": lambda d: f"Created {d.get('created')}.",
        "copy": lambda d: f"Copied to {d.get('copied')}.",
        "move": lambda d: f"Moved to {d.get('moved')}.",
        "rename": lambda d: f"Renamed to {d.get('renamed')}.",
        "delete": lambda d: f"Moved {d.get('recycled')} to the Recycle Bin.",
        "open": lambda d: f"Opened {d.get('opened')} on the PC.",
        "extract": lambda d: f"Extracted {d.get('files')} files into {d.get('extracted_to')}.",
        "zip": lambda d: (
            f"Made {d.get('zip')} ({_size(d.get('size'))}, {d.get('files')} files, checked)."
            + (
                f" {d.get('skipped_count')} file(s) could not be read and were left out."
                if d.get("skipped_count")
                else ""
            )
        ),
    }
    text = summaries.get(op, lambda d: "Done.")(data)
    if data.get("verified") is False:
        text += " (I couldn't confirm the result on the PC.)"
    await _result_message(db, command.user_id, command, "completed", text)
    return True
