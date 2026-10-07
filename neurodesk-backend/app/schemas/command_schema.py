from pydantic import BaseModel
from typing import Optional
from datetime import datetime

class CommandCreate(BaseModel):
    command: str
    device_id: Optional[int] = None  # none: the default PC, the only one connected, or the user is asked
    conversation_id: Optional[int] = None  # the chat this message belongs to
    source: Optional[str] = None  # "mobile" | "desktop": which app sent it (decides where approvals are asked)

class CommandOut(BaseModel):
    id: int
    user_id: int
    device_id: Optional[int]
    command: str
    status: str
    execution_plan: Optional[str]
    created_at: datetime

    class Config:
        from_attributes = True
