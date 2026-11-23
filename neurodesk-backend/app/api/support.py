"""Help & Support: bug reports (with an optional screenshot), feedback with a star rating, support
messages and account-deletion requests from the apps.

Each message is appended as one JSON line to MEDIA_DIR/support/messages.jsonl (screenshots sit next to
it), where the project team reads them. Nothing is sent anywhere else.
"""

import json
import os
import secrets
from datetime import datetime
from pathlib import Path
from typing import Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile

from app.api.deps import get_current_user
from app.database.models import User

router = APIRouter(prefix="/support", tags=["Support"])

SUPPORT_DIR = Path(os.environ.get("MEDIA_DIR", "media")) / "support"
KINDS = {"bug", "feedback", "support", "delete_account"}
MAX_SHOT = 4 * 1024 * 1024
_TYPES = {b"\xff\xd8\xff": "jpg", b"\x89PNG\r\n\x1a\n": "png"}


@router.post("/messages", status_code=201)
async def send_message(
    kind: str = Form(...),
    message: str = Form("", max_length=4000),
    rating: Optional[int] = Form(None),
    diagnostics: str = Form("", max_length=2000),
    screenshot: Optional[UploadFile] = File(None),
    user: User = Depends(get_current_user),
):
    if kind not in KINDS:
        raise HTTPException(status_code=400, detail="Unknown kind of message")
    if rating is not None and not 1 <= rating <= 5:
        raise HTTPException(status_code=400, detail="The rating is 1 to 5 stars")
    if kind != "delete_account" and not message.strip() and rating is None:
        raise HTTPException(status_code=400, detail="Write a message first")
    SUPPORT_DIR.mkdir(parents=True, exist_ok=True)
    ref = secrets.token_hex(4).upper()
    shot_name = None
    if screenshot is not None:
        data = await screenshot.read(MAX_SHOT + 1)
        if len(data) > MAX_SHOT:
            raise HTTPException(status_code=413, detail="That screenshot is too large (4 MB at most).")
        ext = next((e for magic, e in _TYPES.items() if data.startswith(magic)), None)
        if ext is None:
            raise HTTPException(status_code=415, detail="Attach a JPEG or PNG screenshot.")
        shot_name = f"{ref}.{ext}"
        (SUPPORT_DIR / shot_name).write_bytes(data)
    entry = {
        "ref": ref,
        "at": datetime.utcnow().isoformat() + "Z",
        "kind": kind,
        "user_id": user.id,
        "email": user.email,
        "message": message.strip(),
        "rating": rating,
        "diagnostics": diagnostics.strip(),
        "screenshot": shot_name,
    }
    with open(SUPPORT_DIR / "messages.jsonl", "a", encoding="utf-8") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")
    try:  # also kept in the database so the admin portal can list it (the file stays as it was)
        from app.database.db import SessionLocal
        from app.database.portal_models import UserFeedback

        db = SessionLocal()
        try:
            db.add(
                UserFeedback(
                    ref=ref,
                    user_id=user.id,
                    email=user.email,
                    kind=kind,
                    message=message.strip(),
                    rating=rating,
                    screenshot=shot_name,
                    diagnostics=diagnostics.strip(),
                )
            )
            db.commit()
        finally:
            db.close()
    except Exception:
        import logging

        logging.getLogger("neurodesk.support").exception("could not store the feedback in the database")
    return {"ref": ref}
