"""Plain conversation with the assistant ("chat only" mode in the app): no task runs on the PC.

Signed-in users only, on the server's own model, with a per-user hourly limit, so nobody can spend the
AI quota from outside the app. With a conversation id, both sides are saved in that conversation like
any other message.
"""

import logging
import time
from collections import defaultdict, deque
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from fastapi.concurrency import run_in_threadpool
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.core.config import settings
from app.database.models import User
from app.services import ai_service, conversation_service

log = logging.getLogger("neurodesk.chat")
router = APIRouter(prefix="/chat", tags=["Chat"])

PER_HOUR = 60
_recent: dict = defaultdict(deque)  # user id -> times of their recent requests

SYSTEM = (
    "You are NeuroDesk Ai, a helpful assistant inside an app that controls the user's Windows PC from their phone. "
    "In this mode you only talk: you cannot run anything on the PC, so never say you did. If the user wants something "
    'done on the PC, tell them to switch the chat to "Run commands on my PC". Keep answers short and clear.'
)


class ChatRequest(BaseModel):
    input: str = Field(min_length=1, max_length=4000)
    conversation_id: Optional[int] = None


def _rate_limit(user_id: int) -> None:
    now = time.time()
    q = _recent[user_id]
    while q and now - q[0] > 3600:
        q.popleft()
    if len(q) >= PER_HOUR:
        raise HTTPException(
            status_code=429, detail=f"You can send up to {PER_HOUR} chat messages an hour. Try again a little later."
        )
    q.append(now)


def _reply(history: list, text: str) -> Optional[str]:
    client = ai_service._get_groq_client()
    if client is None:
        return None
    extra = {"reasoning_effort": settings.GROQ_REASONING_EFFORT} if "gpt-oss" in settings.GROQ_MODEL else {}
    try:
        r = client.chat.completions.create(
            model=settings.GROQ_MODEL,
            messages=[{"role": "system", "content": SYSTEM}, *history, {"role": "user", "content": text}],
            max_tokens=800,
            temperature=0.5,
            **extra,
        )
        return (r.choices[0].message.content or "").strip() or None
    except Exception as exc:
        log.error("chat reply failed: %s: %s", type(exc).__name__, str(exc)[:200])
        return None


@router.post("/groq")
async def chat(request: ChatRequest, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    _rate_limit(user.id)
    conv = None
    history: list = []
    if request.conversation_id is not None:
        conv = conversation_service.get_owned(db, user.id, request.conversation_id)
        if conv is None:
            raise HTTPException(status_code=404, detail="Conversation not found")
        # the last few things said in this chat, so a follow-up question makes sense
        rows = (
            db.query(conversation_service.Message)
            .filter(
                conversation_service.Message.conversation_id == conv.id,
                conversation_service.Message.message_type.in_(["text", "result"]),
            )
            .order_by(conversation_service.Message.id.desc())
            .limit(8)
            .all()
        )
        history = [
            {"role": "user" if m.role == "user" else "assistant", "content": (m.content or "")[:1500]}
            for m in reversed(rows)
        ]
        msg = conversation_service.add_message(
            db, conv, "user", request.input, meta={"source": "mobile", "mode": "chat"}
        )
        if conversation_service.set_provisional_title(conv, request.input):
            db.commit()
        await conversation_service.push_message(db, user.id, msg)

    answer = await run_in_threadpool(_reply, history, request.input)
    if answer is None:
        raise HTTPException(status_code=503, detail="The assistant is not available right now. Try again in a moment.")
    if conv is not None:
        reply = conversation_service.add_message(db, conv, "assistant", answer, meta={"mode": "chat"})
        await conversation_service.push_message(db, user.id, reply)
    return {"output_text": answer, "conversation_id": conv.id if conv else None}
