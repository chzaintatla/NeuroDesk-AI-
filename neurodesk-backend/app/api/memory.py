from typing import Optional, List
from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, UserMemory

router = APIRouter(prefix="/memory", tags=["Memory"])

class MemoryStoreRequest(BaseModel):
    # Accept both naming conventions
    content: Optional[str] = None
    value: Optional[str] = None
    key: Optional[str] = None
    tags: Optional[List[str]] = None

@router.post("/store")
def store_memory(mem: MemoryStoreRequest, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    content_val = mem.content or mem.value or ""
    key_val = mem.key or (",".join(mem.tags) if mem.tags else "")
    entry = UserMemory(user_id=user.id, key=key_val, value=content_val)
    db.add(entry)
    db.commit()
    db.refresh(entry)
    return {"status": "stored", "memory_id": entry.id}

@router.get("/search")
def search_memory(
    query: Optional[str] = Query(None),
    key: Optional[str] = Query(None),
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    search_term = query or key or ""
    q = db.query(UserMemory).filter(UserMemory.user_id == user.id)
    if search_term:
        q = q.filter(
            UserMemory.value.contains(search_term) | UserMemory.key.contains(search_term)
        )
    results = q.all()
    items = [
        {"id": m.id, "key": m.key, "content": m.value, "tags": m.key.split(",") if m.key else []}
        for m in results
    ]
    return {"results": items}


@router.get("/")
def list_memory(limit: int = Query(100, ge=1, le=500), user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The user's notes, newest first."""
    rows = db.query(UserMemory).filter(UserMemory.user_id == user.id).order_by(UserMemory.id.desc()).limit(limit).all()
    return [{"id": m.id, "key": m.key, "content": m.value, "tags": m.key.split(",") if m.key else []} for m in rows]


@router.delete("/{memory_id}")
def delete_memory(memory_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    row = db.query(UserMemory).filter(UserMemory.id == memory_id, UserMemory.user_id == user.id).first()
    if not row:
        raise HTTPException(status_code=404, detail="Note not found")
    db.delete(row)
    db.commit()
    return {"status": "deleted"}