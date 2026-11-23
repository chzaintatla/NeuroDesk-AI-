from pydantic import BaseModel, Field
from typing import Optional
from datetime import datetime


class CommandCreate(BaseModel):
    command: str
    device_id: Optional[int] = None  # none: the default PC, the only one connected, or the user is asked
    conversation_id: Optional[int] = None  # the chat this message belongs to
    source: Optional[str] = None  # "mobile" | "desktop": which app sent it (decides where approvals are asked)
    client_message_id: Optional[str] = Field(
        None, max_length=64
    )  # chosen by the app; a resend with the same id is not run again
    tz_offset_minutes: Optional[int] = None  # the phone's / PC's offset from UTC, for "today" and "yesterday"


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
