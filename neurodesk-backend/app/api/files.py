import os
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


@router.post("/upload")
async def upload_file(
    file: UploadFile = File(...),
    command_id: int = Form(0),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Desktop uploads a found file; returns a file_id for the phone to download."""
    file_id = str(uuid.uuid4())
    ext = os.path.splitext(file.filename or "")[1]
    dest_path = os.path.join(FILES_DIR, f"{file_id}{ext}")

    contents = await file.read()
    if len(contents) > 100 * 1024 * 1024:  # 100 MB cap
        raise HTTPException(status_code=413, detail="File too large (max 100 MB)")

    with open(dest_path, "wb") as f:
        f.write(contents)

    _file_registry[file_id] = {
        "path": dest_path,
        "original_name": file.filename or "file",
        "user_id": current_user.id,
        "command_id": command_id,
    }

    return {"file_id": file_id, "name": file.filename, "size": len(contents)}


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
