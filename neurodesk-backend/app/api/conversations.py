"""Chat history: conversations, their messages, search, and sending a message into a conversation."""

from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.models import Message, User
from app.services import context_service, conversation_service as cs

router = APIRouter(prefix="/conversations", tags=["Conversations"])


class ConversationCreate(BaseModel):
    title: Optional[str] = Field(default=None, max_length=80)


class ConversationPatch(BaseModel):
    title: Optional[str] = Field(default=None, max_length=80)
    is_archived: Optional[bool] = None


class MessageIn(BaseModel):
    content: str = Field(min_length=1, max_length=2000)
    device_id: Optional[int] = None  # none: the default PC, the only one connected, or the user is asked
    source: Optional[str] = None
    client_message_id: Optional[str] = Field(
        None, max_length=64
    )  # chosen by the app; a resend with the same id is not run again
    tz_offset_minutes: Optional[int] = None  # the phone's / PC's offset from UTC, for "today" and "yesterday"


def _owned(db: Session, user: User, conversation_id: int, include_deleted: bool = False):
    conv = cs.get_owned(db, user.id, conversation_id, include_deleted)
    if not conv:
        raise HTTPException(status_code=404, detail="Conversation not found")
    return conv


@router.post("", status_code=201)
@router.post("/", status_code=201, include_in_schema=False)
def create_conversation(
    body: ConversationCreate, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    return cs.conversation_out(db, cs.create(db, user.id, (body.title or "").strip() or None))


@router.get("")
@router.get("/", include_in_schema=False)
def list_conversations(
    archived: bool = False,
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return cs.list_for(db, user.id, archived, limit, offset)


@router.get("/search")
def search_conversations(
    q: str = Query("", max_length=100), user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    return cs.search(db, user.id, q)


@router.get("/{conversation_id}")
def get_conversation(conversation_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return cs.conversation_out(db, _owned(db, user, conversation_id))


@router.patch("/{conversation_id}")
def patch_conversation(
    conversation_id: int, body: ConversationPatch, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    conv = _owned(db, user, conversation_id)
    if body.title is not None:
        title = " ".join(body.title.split())
        if not title:
            raise HTTPException(status_code=400, detail="A title cannot be empty")
        conv.title = title
        conv.title_state = "user"  # a name chosen by hand is never replaced by the AI
    if body.is_archived is not None:
        conv.is_archived = 1 if body.is_archived else 0
    db.commit()
    return cs.conversation_out(db, conv)


@router.delete("/{conversation_id}")
def delete_conversation(conversation_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Soft delete: hidden everywhere, the rows stay."""
    conv = _owned(db, user, conversation_id)
    conv.is_deleted = 1
    db.commit()
    return {"status": "deleted"}


@router.get("/{conversation_id}/messages")
def get_messages(
    conversation_id: int,
    limit: int = Query(50, ge=1, le=100),
    before: Optional[int] = None,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return cs.messages_page(db, _owned(db, user, conversation_id), limit, before)


@router.get("/{conversation_id}/context")
def get_context(
    conversation_id: int, device_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    """What the planner would be told right now (useful for checking why a follow-up was understood a certain way)."""
    _owned(db, user, conversation_id)
    return {"context": context_service.build_chat_context(db, conversation_id, device_id)}


@router.post("/{conversation_id}/messages")
async def send_message(
    conversation_id: int, body: MessageIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    """Adds the user's message to the thread and runs it: understood in the light of the conversation and the PC's
    state, permission-checked, and sent to the PC. Returns the new messages and the task."""
    from app.api.commands import plan_and_dispatch  # imported here: commands also uses conversations

    _owned(db, user, conversation_id)
    command = await plan_and_dispatch(
        db,
        user,
        body.device_id,
        body.content.strip(),
        body.source or "mobile",
        conversation_id,
        client_message_id=body.client_message_id,
        tz_offset_minutes=body.tz_offset_minutes,
    )
    user_msg = (
        db.query(Message)
        .filter(Message.conversation_id == conversation_id, Message.role == "user")
        .order_by(Message.id.desc())
        .first()
    )
    reply = (
        db.query(Message)
        .filter(Message.conversation_id == conversation_id, Message.command_id == command.id)
        .order_by(Message.id.asc())
        .first()
        or db.query(Message)
        .filter(Message.conversation_id == conversation_id, Message.role == "assistant")
        .order_by(Message.id.desc())
        .first()
    )
    return {
        "command": {"id": command.id, "status": command.status},
        "user_message": cs.message_out(user_msg) if user_msg else None,
        "assistant_message": cs.message_out(reply, command.status) if reply else None,
    }
