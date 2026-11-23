"""Profile picture: the phone crops and compresses it, uploads it here, and only a reference (avatar_url)
is stored on the user row. The image itself is a file under MEDIA_DIR/avatars, never a database blob.

Only JPEG/PNG up to MAX_BYTES is accepted, checked by its content (not its name). Files get a random
name, so an old picture's address stops working once it is replaced or removed.
"""

import os
import re
import secrets
from pathlib import Path

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_db, get_current_user
from app.database.models import User

router = APIRouter(tags=["Profile picture"])

MAX_BYTES = 2 * 1024 * 1024
AVATAR_DIR = Path(os.environ.get("MEDIA_DIR", "media")) / "avatars"
_NAME = re.compile(r"^[A-Za-z0-9_-]{8,64}\.(jpg|png)$")
_TYPES = {b"\xff\xd8\xff": "jpg", b"\x89PNG\r\n\x1a\n": "png"}


def _kind(data: bytes):
    for magic, ext in _TYPES.items():
        if data.startswith(magic):
            return ext
    return None


def _delete_file(url):
    name = (url or "").rsplit("/", 1)[-1]
    if _NAME.match(name):
        try:
            (AVATAR_DIR / name).unlink(missing_ok=True)
        except OSError:
            pass


@router.post("/auth/avatar")
async def upload_avatar(
    file: UploadFile = File(...), db: Session = Depends(get_db), user: User = Depends(get_current_user)
):
    data = await file.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise HTTPException(status_code=413, detail="That picture is too large (2 MB at most).")
    ext = _kind(data)
    if ext is None:
        raise HTTPException(status_code=415, detail="Use a JPEG or PNG picture.")
    AVATAR_DIR.mkdir(parents=True, exist_ok=True)
    name = f"{user.id}_{secrets.token_urlsafe(12)}.{ext}"
    (AVATAR_DIR / name).write_bytes(data)
    old = user.avatar_url
    user.avatar_url = f"/media/avatars/{name}"
    db.commit()
    _delete_file(old)  # replaced: the old file goes
    return {"avatar_url": user.avatar_url}


@router.delete("/auth/avatar")
def delete_avatar(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    _delete_file(user.avatar_url)
    user.avatar_url = None
    db.commit()
    return {"avatar_url": None}


@router.get("/media/avatars/{name}")
def get_avatar(name: str):
    if not _NAME.match(name) or not (AVATAR_DIR / name).is_file():
        raise HTTPException(status_code=404, detail="Not found")
    return FileResponse(
        AVATAR_DIR / name,
        media_type="image/png" if name.endswith(".png") else "image/jpeg",
        headers={"Cache-Control": "private, max-age=86400"},
    )


class PresetIn(BaseModel):
    preset: int = Field(ge=0, le=31)


@router.put("/auth/avatar/preset")
def set_avatar_preset(body: PresetIn, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    """A ready-made robot picture, kept as "preset:<n>" so the phone and the PC show the same one."""
    _delete_file(user.avatar_url)
    user.avatar_url = f"preset:{body.preset}"
    db.commit()
    return {"avatar_url": user.avatar_url}
