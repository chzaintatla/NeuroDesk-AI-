"""Chat threads: create, list, search, rename, archive, delete (soft), and the messages inside them.

A message is what is said; a task is what is done. A task message points at its Command, and when
the Command finishes a result message is added to the same thread, so reopening a conversation later
shows what was asked, what ran and how it ended.
"""

import asyncio
import json
import logging
import re
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from app.database.db import SessionLocal
from app.database.models import Command, Conversation, Device, Message
from app.websocket.manager import manager
from app.websocket.protocol import build_message

log = logging.getLogger("neurodesk.conversations")

DEFAULT_TITLE = "New conversation"
MAX_PAGE = 100


def iso(d: Optional[datetime]) -> Optional[str]:
    return d.isoformat() + "Z" if d else None


def get_owned(db: Session, user_id: int, conversation_id: int, include_deleted: bool = False) -> Optional[Conversation]:
    q = db.query(Conversation).filter(Conversation.id == conversation_id, Conversation.user_id == user_id)
    if not include_deleted:
        q = q.filter(Conversation.is_deleted == 0)
    return q.first()


def create(db: Session, user_id: int, title: Optional[str] = None) -> Conversation:
    now = datetime.utcnow()
    conv = Conversation(
        user_id=user_id,
        title=(title or DEFAULT_TITLE)[:80],
        title_state="user" if title else "auto",
        created_at=now,
        updated_at=now,
        last_message_at=now,
    )
    db.add(conv)
    db.commit()
    db.refresh(conv)
    return conv


def _preview(db: Session, conversation_id: int) -> str:
    m = db.query(Message).filter(Message.conversation_id == conversation_id).order_by(Message.id.desc()).first()
    if not m:
        return ""
    text = " ".join((m.content or "").split())
    return text[:90]


def conversation_out(db: Session, c: Conversation) -> dict:
    return {
        "id": c.id,
        "title": c.title or DEFAULT_TITLE,
        "preview": _preview(db, c.id),
        "created_at": iso(c.created_at),
        "updated_at": iso(c.updated_at),
        "last_message_at": iso(c.last_message_at),
        "is_archived": bool(c.is_archived),
        # the browser profile this chat automates (chosen with "browser automation"), or null: forms need one
        "browser_label": c.browser_label if c.browser_install_id else None,
    }


def message_out(m: Message, command_status: Optional[str] = None) -> dict:
    try:
        meta = json.loads(m.meta) if m.meta else {}
    except Exception:
        meta = {}
    out = {
        "id": m.id,
        "conversation_id": m.conversation_id,
        "role": m.role,
        "content": m.content,
        "message_type": m.message_type,
        "command_id": m.command_id,
        "meta": meta,
        "created_at": iso(m.created_at),
    }
    if m.command_id is not None:
        out["command_status"] = command_status
    return out


def add_message(
    db: Session,
    conv: Conversation,
    role: str,
    content: str,
    message_type: str = "text",
    command_id: Optional[int] = None,
    meta: Optional[dict] = None,
    client_message_id: Optional[str] = None,
) -> Message:
    now = datetime.utcnow()
    msg = Message(
        conversation_id=conv.id,
        role=role,
        content=content,
        message_type=message_type,
        command_id=command_id,
        meta=json.dumps(meta) if meta else None,
        created_at=now,
        client_message_id=client_message_id,
    )
    db.add(msg)
    conv.last_message_at = now
    conv.updated_at = now
    db.commit()
    db.refresh(msg)
    return msg


def messages_page(db: Session, conv: Conversation, limit: int = 50, before: Optional[int] = None) -> dict:
    """The newest `limit` messages (older than `before` when given), oldest first, plus whether there are more."""
    limit = max(1, min(limit, MAX_PAGE))
    q = db.query(Message).filter(Message.conversation_id == conv.id)
    if before is not None:
        q = q.filter(Message.id < before)
    rows = q.order_by(Message.id.desc()).limit(limit + 1).all()
    has_more = len(rows) > limit
    rows = list(reversed(rows[:limit]))
    ids = [m.command_id for m in rows if m.command_id is not None]
    statuses = {c.id: c.status for c in db.query(Command).filter(Command.id.in_(ids)).all()} if ids else {}
    return {"messages": [message_out(m, statuses.get(m.command_id)) for m in rows], "has_more": has_more}


def list_for(db: Session, user_id: int, archived: bool = False, limit: int = 50, offset: int = 0) -> list:
    rows = (
        db.query(Conversation)
        .filter(
            Conversation.user_id == user_id,
            Conversation.is_deleted == 0,
            Conversation.is_archived == (1 if archived else 0),
        )
        .order_by(Conversation.last_message_at.desc(), Conversation.id.desc())
        .offset(max(0, offset))
        .limit(max(1, min(limit, 200)))
        .all()
    )
    return [conversation_out(db, c) for c in rows]


def search(db: Session, user_id: int, q: str, limit: int = 30) -> list:
    """Conversations whose title, or any message in them, contains the text."""
    term = f"%{q.strip()}%"
    if not q.strip():
        return []
    by_title = db.query(Conversation.id).filter(
        Conversation.user_id == user_id, Conversation.is_deleted == 0, Conversation.title.ilike(term)
    )
    by_message = (
        db.query(Message.conversation_id)
        .join(Conversation, Conversation.id == Message.conversation_id)
        .filter(Conversation.user_id == user_id, Conversation.is_deleted == 0, Message.content.ilike(term))
    )
    ids = {r[0] for r in by_title.all()} | {r[0] for r in by_message.all()}
    if not ids:
        return []
    rows = (
        db.query(Conversation)
        .filter(Conversation.id.in_(ids))
        .order_by(Conversation.last_message_at.desc())
        .limit(limit)
        .all()
    )
    out = []
    for c in rows:
        item = conversation_out(db, c)
        hit = (
            db.query(Message)
            .filter(Message.conversation_id == c.id, Message.content.ilike(term))
            .order_by(Message.id.desc())
            .first()
        )
        if hit:
            item["match"] = " ".join((hit.content or "").split())[:120]
        out.append(item)
    return out


# ------------------------------------------------------------------ titles

_FILLER = re.compile(
    r"^(please|pls|can you|could you|would you|will you|hey|hi|hello|ok|okay|i want to|i need to|i would like to|i'd like to)\s+",
    re.I,
)


def provisional_title(text: str) -> str:
    """First few words of the first request, so a new chat is never called 'New conversation' for long."""
    t = " ".join((text or "").split())
    while True:
        stripped = _FILLER.sub("", t)
        if stripped == t:
            break
        t = stripped
    words = t.split(" ")[:6]
    title = " ".join(words).strip(" .,!?:;")
    if not title:
        return DEFAULT_TITLE
    title = title[0].upper() + title[1:]
    return title[:40]


def set_provisional_title(conv: Conversation, first_text: str) -> bool:
    if conv.title_state == "auto" and (conv.title in (None, "", DEFAULT_TITLE)):
        conv.title = provisional_title(first_text)
        return True
    return False


def _ai_title_sync(conversation_id: int) -> Optional[str]:
    from app.services.ai_service import llm_json  # imported lazily: it pulls in the AI client

    db = SessionLocal()
    try:
        conv = db.query(Conversation).filter(Conversation.id == conversation_id).first()
        if not conv or conv.title_state != "auto":
            return None
        msgs = (
            db.query(Message)
            .filter(Message.conversation_id == conversation_id, Message.role == "user")
            .order_by(Message.id.asc())
            .limit(4)
            .all()
        )
        if not msgs:
            return None
        convo = "\n".join(f"- {m.content[:200]}" for m in msgs)
        raw = llm_json(
            [
                {
                    "role": "system",
                    "content": 'You name chat conversations. Reply with JSON: {"title": "<2 to 5 words, no quotes, no trailing punctuation>"}',
                },
                {"role": "user", "content": "What the user asked their PC assistant:\n" + convo},
            ],
            max_tokens=60,
        )
        if not raw:
            return None
        title = " ".join(str(json.loads(raw).get("title", "")).split()).strip(" .\"'")
        if not (2 <= len(title) <= 50):
            return None
        conv.title = title
        conv.title_state = "ai"
        db.commit()
        return title
    except Exception as exc:  # a failed title must never affect the chat
        log.info("AI title skipped: %s", exc)
        return None
    finally:
        db.close()


async def improve_title_later(conversation_id: int, user_id: int) -> None:
    """After a couple of messages, ask the model for a better title in the background and tell the apps."""
    try:
        title = await asyncio.get_running_loop().run_in_executor(None, _ai_title_sync, conversation_id)
    except Exception:
        return
    if title:
        db = SessionLocal()
        try:
            await push_conversation_updated(db, user_id, conversation_id, title)
        finally:
            db.close()


# ------------------------------------------------------------------ live push


def _device_ids(db: Session, user_id: int) -> list:
    return [d.id for d in db.query(Device).filter(Device.user_id == user_id).all()]


async def push_message(db: Session, user_id: int, msg: Message, status: Optional[str] = None) -> None:
    payload = {"conversation_id": msg.conversation_id, "message": message_out(msg, status)}
    envelope = build_message("chat.message", payload, task_id=str(msg.command_id) if msg.command_id else None)
    for did in _device_ids(db, user_id):
        await manager.send_to_device(envelope, did)


async def push_conversation_updated(db: Session, user_id: int, conversation_id: int, title: str) -> None:
    envelope = build_message("conversation.updated", {"conversation_id": conversation_id, "title": title})
    for did in _device_ids(db, user_id):
        await manager.send_to_device(envelope, did)


# ------------------------------------------------------------------ tasks inside a conversation


def first_line(text: str, limit: int = 160) -> str:
    for line in (text or "").splitlines():
        if line.strip():
            return line.strip()[:limit]
    return ""


def add_task_message(db: Session, conv: Conversation, command: Command, source: str = "") -> Message:
    return add_message(
        db,
        conv,
        "assistant",
        f"On it: {command.command}",
        "task",
        command.id,
        {"command": command.command, "source": source},
    )


def attach_file(db: Session, command_id, device_id: int, file_id: str, file_name: str) -> None:
    """Records the file a task produced (a screenshot) on its saved result message."""
    if not isinstance(command_id, int) or not re.fullmatch(r"[0-9a-f\-]{8,64}", file_id):
        return
    command = db.query(Command).filter(Command.id == command_id, Command.device_id == device_id).first()
    if not command:
        return
    msg = db.query(Message).filter(Message.command_id == command_id, Message.message_type == "result").first()
    if not msg:
        return
    meta = json.loads(msg.meta) if msg.meta else {}
    meta.update({"file_id": file_id, "file_name": file_name[:200]})
    msg.meta = json.dumps(meta)
    db.commit()


def add_result_message(
    db: Session, command: Command, status: str, output: str, tool_result: Optional[dict] = None
) -> Optional[Message]:
    """Adds the outcome of a finished task to the thread it came from (once)."""
    if not command.conversation_id:
        return None
    conv = db.query(Conversation).filter(Conversation.id == command.conversation_id).first()
    if not conv:
        return None
    exists = (
        db.query(Message)
        .filter(Message.command_id == command.id, Message.message_type.in_(["result", "link_results"]))
        .first()
    )
    if exists:
        return None
    clean = (output or "").split("At line:")[0].strip()
    clean = "\n".join(l for l in clean.splitlines() if not l.startswith(("FILE:", "ZIP:"))).strip()
    meta = {"status": status}
    if tool_result:
        meta["tool_result"] = tool_result
    if status == "completed":
        text = clean[:1200] if clean else "Done."
        kind = "result"
        try:
            from app.services import search_service

            raw_results = None
            if tool_result and isinstance(tool_result, dict):
                raw_results = (
                    tool_result.get("results")
                    or (tool_result.get("data") or {}).get("results")
                    or tool_result.get("items")
                )
            if not raw_results and output and output.startswith("__link_results:"):
                kind = "link_results"
            elif raw_results and isinstance(raw_results, list) and len(raw_results) > 0:
                ranked = search_service.rank_and_dedupe_search_results(command.command or "", raw_results, count=10)
                if ranked:
                    link_meta = search_service.format_link_results_meta(command.command or "", ranked)
                    meta["link_results"] = link_meta
                    kind = "link_results"
                    text = f"__link_results:{json.dumps(link_meta)}\n{text}"
        except Exception:
            pass
    elif status == "failed":
        refused = False
        try:
            refused = json.loads(command.execution_plan or "{}").get("action") == "refused"
        except Exception:
            pass
        # a request NeuroDesk declined (impossible, unsafe, nothing to run) is explained as it is, not as a task that broke
        text = (
            clean[:1200] if (refused and clean) else "That did not work. " + (first_line(clean) or "The task failed.")
        )
        kind = "result"
    elif status == "cancelled":
        # a plain stop says so; a task closed for a reason (expired, cancelled request, blocked) says why
        text = clean[:600] if clean else "Task stopped."
        kind = "result"
    else:  # denied
        text = "Blocked by your permission settings."
        kind = "result"
    meta = {"status": status}
    if tool_result:
        meta["tool_result"] = tool_result  # {success, tool, message, data?, error_code?, screenshot_required}
    if (
        kind == "result"
    ):  # answer in the language the person wrote in (Urdu, Roman Urdu, Arabic, Hindi ...); the English text is kept in the meta
        from app.understanding import multilingual

        english = text
        text, lang = multilingual.localize_result(db, command.conversation_id, command.command or "", text)
        if lang:
            meta.update({"lang": lang, "english": english[:1500]})
    return add_message(db, conv, "assistant", text, kind, command.id, meta)


def find_by_client_id(db: Session, conversation_id: int, client_message_id: str) -> Optional[Message]:
    """The user message the app already sent with this id, if any."""
    return (
        db.query(Message)
        .filter(
            Message.conversation_id == conversation_id,
            Message.role == "user",
            Message.client_message_id == client_message_id,
        )
        .first()
    )


def command_after(db: Session, conversation_id: int, user_msg: Message) -> Optional[Command]:
    """The task that message started: the first one in its chat created at or after it (None while still planning)."""
    return (
        db.query(Command)
        .filter(Command.conversation_id == conversation_id, Command.created_at >= user_msg.created_at)
        .order_by(Command.id.asc())
        .first()
    )
