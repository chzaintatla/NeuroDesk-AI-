from pydantic import BaseModel
from typing import Optional
from datetime import datetime

class CommandCreate(BaseModel):
    command: str
    device_id: int
    conversation_id: Optional[int] = None  # the chat this message belongs to
    source: Optional[str] = None  # "mobile" | "desktop": which app sent it (decides where approvals are asked)

class CommandOut(BaseModel):
    id: int
    user_id: int
    device_id: int
    command: str
    status: str
    execution_plan: Optional[str]
    created_at: datetime

    class Config:
        from_attributes = True
