from typing import Optional, List
from fastapi import APIRouter, Depends, Query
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
