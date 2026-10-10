import os
import re
import time
import uuid
from fastapi import APIRouter, Depends, HTTPException, UploadFile, File, Form
from fastapi.responses import FileResponse
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.database.models import User

router = APIRouter(prefix="/files", tags=["Files"])

# Temporary file storage directory
FILES_DIR = os.path.join(os.path.dirname(__file__), "..", "..", "temp_files")
os.makedirs(FILES_DIR, exist_ok=True)

# In-memory registry: file_id -> {path, original_name, user_id}
_file_registry: dict[str, dict] = {}
MAX_BYTES = 100 * 1024 * 1024
RETENTION_SECONDS = 7 * 24 * 3600  # files and screenshots from tasks are deleted after a week


def purge_old(now: float = None) -> int:
    """Deletes stored files older than the retention period (called by the background sweep)."""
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
    for file_id in [k for k, v in _file_registry.items() if not os.path.exists(v["path"])]:
        _file_registry.pop(file_id, None)
    return removed


@router.post("/upload")
async def upload_file(
    file: UploadFile = File(...),
    command_id: int = Form(0),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Desktop uploads a found file; returns a file_id for the phone to download."""
    file_id = str(uuid.uuid4())
    ext = os.path.splitext(os.path.basename(file.filename or ""))[1]
    ext = ext if re.fullmatch(r"\.[A-Za-z0-9]{1,10}", ext or "") else ""  # never a path, only a plain extension
    dest_path = os.path.join(FILES_DIR, f"{file_id}{ext}")

    size = 0
    with open(dest_path, "wb") as f:  # streamed to disk with a running cap, never held whole in memory
        while chunk := await file.read(1024 * 1024):
            size += len(chunk)
            if size > MAX_BYTES:
                f.close()
                os.remove(dest_path)
                raise HTTPException(status_code=413, detail="File too large (max 100 MB)")
            f.write(chunk)

    _file_registry[file_id] = {
        "path": dest_path,
        "original_name": os.path.basename(file.filename or "file")[:200] or "file",
        "user_id": current_user.id,
        "command_id": command_id,
    }

    return {"file_id": file_id, "name": os.path.basename(file.filename or "file"), "size": size}


@router.get("/{file_id}")
async def download_file(
    file_id: str,
    current_user: User = Depends(get_current_user),
):
    """Phone downloads a file by ID."""
    meta = _file_registry.get(file_id)
    if not meta:
        raise HTTPException(status_code=404, detail="File not found or expired")
    if meta["user_id"] != current_user.id:
        raise HTTPException(status_code=403, detail="Forbidden")
    if not os.path.exists(meta["path"]):
        raise HTTPException(status_code=404, detail="File no longer available on server")

    return FileResponse(
        meta["path"],
        filename=meta["original_name"],
        media_type="application/octet-stream",
    )
