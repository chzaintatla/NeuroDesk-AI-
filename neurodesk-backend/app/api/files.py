"""Chat attachments (ChatAttachmentService): files sent from the PC into a conversation, ZIPs of folders, screenshots.

Upload: the PC's agent (signed in as the user) streams the file here with a size cap; the server computes its SHA-256
and size, which the agent compares with its own before the chat shows the file as sent. Download: only the owner,
by an unguessable id (never a PC path). Files are deleted after ATTACHMENT_RETENTION_DAYS.
"""

import hashlib
import os
import re
import time
import uuid
from datetime import datetime
from typing import Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile
from fastapi.responses import FileResponse
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.core.config import settings
from app.database.models import Attachment, Command, User

router = APIRouter(prefix="/files", tags=["Files"])

FILES_DIR = settings.FILES_DIR or os.path.join(os.path.dirname(__file__), "..", "..", "temp_files")
os.makedirs(FILES_DIR, exist_ok=True)
MAX_BYTES = settings.ATTACHMENT_MAX_MB * 1024 * 1024
RETENTION_SECONDS = settings.ATTACHMENT_RETENTION_DAYS * 24 * 3600


def purge_old(now: Optional[float] = None, db: Optional[Session] = None) -> int:
    """Deletes stored files (and their rows) older than the retention period (called by the background sweep)."""
    now = now or time.time()
    removed = 0
    for name in os.listdir(FILES_DIR):
        path = os.path.join(FILES_DIR, name)
        try:
            if os.path.isfile(path) and now - os.path.getmtime(path) > RETENTION_SECONDS:
                os.remove(path)
                removed += 1
        except OSError:
            continue
    if db is not None:
        cutoff = datetime.utcfromtimestamp(now - RETENTION_SECONDS)
        db.query(Attachment).filter(Attachment.created_at < cutoff).delete()
        db.commit()
    return removed


@router.post("/upload")
async def upload_file(
    file: UploadFile = File(...),
    command_id: int = Form(0),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """The PC uploads a file the user asked to send; returns its id, size and checksum."""
    file_id = str(uuid.uuid4())
    name = os.path.basename((file.filename or "file").replace("\\", "/"))[:200] or "file"
    ext = os.path.splitext(name)[1]
    ext = ext if re.fullmatch(r"\.[A-Za-z0-9]{1,10}", ext or "") else ""  # never a path, only a plain extension
    stored = f"{file_id}{ext}"
    dest_path = os.path.join(FILES_DIR, stored)

    size, digest = 0, hashlib.sha256()
    with open(dest_path, "wb") as f:  # streamed to disk with a running cap, never held whole in memory
        while chunk := await file.read(1024 * 1024):
            size += len(chunk)
            if size > MAX_BYTES:
                f.close()
                os.remove(dest_path)
                raise HTTPException(status_code=413, detail=f"File too large (max {settings.ATTACHMENT_MAX_MB} MB)")
            digest.update(chunk)
            f.write(chunk)

    command = (
        db.query(Command).filter(Command.id == command_id, Command.user_id == current_user.id).first()
        if command_id
        else None
    )
    db.add(
        Attachment(
            id=file_id,
            user_id=current_user.id,
            command_id=command.id if command else None,
            conversation_id=command.conversation_id if command else None,
            name=name,
            size=size,
            sha256=digest.hexdigest(),
            stored_name=stored,
        )
    )
    db.commit()
    return {"file_id": file_id, "name": name, "size": size, "sha256": digest.hexdigest()}


@router.get("/{file_id}/info")
def file_info(file_id: str, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    a = _owned(db, file_id, current_user)
    return {
        "file_id": a.id,
        "name": a.name,
        "size": a.size,
        "sha256": a.sha256,
        "conversation_id": a.conversation_id,
        "available": os.path.exists(os.path.join(FILES_DIR, a.stored_name)),
        "created_at": a.created_at.isoformat() + "Z" if a.created_at else None,
    }


def _owned(db: Session, file_id: str, user: User) -> Attachment:
    if not re.fullmatch(r"[0-9a-f\-]{36}", file_id or ""):
        raise HTTPException(status_code=404, detail="File not found")
    a = db.query(Attachment).filter(Attachment.id == file_id).first()
    if a is None:
        raise HTTPException(status_code=404, detail="File not found or expired")
    if a.user_id != user.id:
        raise HTTPException(status_code=403, detail="Forbidden")
    return a


@router.get("/{file_id}")
async def download_file(file_id: str, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The owner downloads a file by its id."""
    a = _owned(db, file_id, current_user)
    path = os.path.join(FILES_DIR, a.stored_name)
    if not os.path.exists(path):
        raise HTTPException(status_code=404, detail="File no longer available on server")
    return FileResponse(path, filename=a.name, media_type="application/octet-stream")


# ---------------------------------------------------------------- the visual file manager (desktop and phone)

from pydantic import BaseModel  # noqa: E402


class FileOpIn(BaseModel):
    device_id: int
    op: str
    args: dict = {}
    conversation_id: Optional[int] = None  # the chat to report in; changes and sends always get one


@router.post("/op")
async def file_op(body: FileOpIn, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """One file operation on the user's PC, run by its agent like any task. Browsing (drives, folders, details,
    search) is not added to a chat; changes and "send to chat" are, so they are saved with their result. The answer
    arrives as the task's result: poll GET /commands/{command_id}/result. Paths are only references here: the
    agent on the PC checks each one before acting."""
    from app.database.models import Device
    from app.services import conversation_service as cs, file_chat

    if body.op not in file_chat.OPS:
        raise HTTPException(status_code=400, detail="Unknown file operation")
    device = db.query(Device).filter(Device.id == body.device_id, Device.user_id == current_user.id).first()
    if device is None:
        raise HTTPException(status_code=404, detail="Device not found")
    args = {k: v for k, v in (body.args or {}).items() if isinstance(v, (str, int, bool)) and len(str(v)) <= 1000}
    _, read_only = file_chat.OPS[body.op]
    conv = None
    if body.conversation_id:
        conv = cs.get_owned(db, current_user.id, body.conversation_id)
        if conv is None:
            raise HTTPException(status_code=404, detail="Conversation not found")
    target = str(args.get("path") or args.get("source") or args.get("root") or args.get("parent") or "This PC")
    name = target.rstrip("\\").rsplit("\\", 1)[-1] or target
    labels = {
        "list_drives": "Show the PC's drives",
        "list_directory": f"Open {name}",
        "details": f"Details of {name}",
        "search": f"Search {name}",
        "search_folders": f"Find folders in {name}",
        "verify_zip": f"Check {name}",
        "open": f"Open {name} on the PC",
        "create_folder": f"Create the folder {args.get('name', '')}",
        "copy": f"Copy {name} to {args.get('destination', '')}",
        "move": f"Move {name} to {args.get('destination', '')}",
        "rename": f"Rename {name} to {args.get('name', '')}",
        "delete": f"Delete {name} (to the Recycle Bin)",
        "zip": f"Zip {name}",
        "extract": f"Extract {name}",
        "send": f"Send {name} to the chat",
    }
    if read_only:
        conv = None
    elif conv is None:
        conv = cs.create(db, current_user.id, labels[body.op][:60])
    if conv is not None:
        user_msg = cs.add_message(db, conv, "user", labels[body.op], meta={"source": "file_manager"})
        await cs.push_message(db, current_user.id, user_msg)
    command = await file_chat.dispatch(
        db,
        current_user,
        device.id,
        conv,
        body.op,
        args,
        labels[body.op],
        {
            "kind": "send" if body.op == "send" else ("view" if body.op == "list_directory" else "change"),
            "item": {"name": name, "path": target, "kind": "unknown"},
        },
        "file_manager",
    )
    return {"command_id": command.id, "status": command.status, "conversation_id": conv.id if conv else None}
