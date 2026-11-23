from datetime import datetime
from pydantic import BaseModel, field_validator
from typing import Optional, List


class DesktopAppAction(BaseModel):
    app_name: str
    device_id: int


class DesktopMouseAction(BaseModel):
    action: str  # click, double_click, move
    x: int
    y: int
    device_id: int


class DesktopKeyboardAction(BaseModel):
    text: str
    device_id: int


class BrowserOpen(BaseModel):
    url: str
    device_id: int


class BrowserLogin(BaseModel):
    url: str
    username: str
    password: str
    device_id: int


class BrowserForm(BaseModel):
    url: str
    form_data: dict
    device_id: int


class ScreenCapture(BaseModel):
    device_id: int


class ScreenOCR(BaseModel):
    image_data: str  # base64 or path
    device_id: int


class SystemCommand(BaseModel):
    command: str
    device_id: int


class EmailSend(BaseModel):
    to_email: str
    subject: str
    body: str


class AgentReport(BaseModel):
    device_id: int
    command_id: int
    status: str
    result: Optional[str]
    log: Optional[str]


class WorkflowCreate(BaseModel):
    name: str
    description: Optional[str]
    device_id: Optional[int]
    steps: List[dict]


class MemoryStore(BaseModel):
    content: str
    tags: Optional[List[str]]


class NotificationOut(BaseModel):
    id: int
    message: str = ""
    is_read: bool = False
    title: str = "NeuroDesk"
    kind: str = "system"
    command_id: Optional[int] = None
    created_at: Optional[datetime] = None

    @field_validator("message", "title", "kind", mode="before")
    @classmethod
    def _none_to_default(cls, v, info):
        return v if v is not None else {"message": "", "title": "NeuroDesk", "kind": "system"}[info.field_name]

    @field_validator("is_read", mode="before")
    @classmethod
    def _int_to_bool(cls, v):
        return bool(v)

    class Config:
        from_attributes = True


class HabitCreate(BaseModel):
    habit: str
    frequency: Optional[int] = 1


class HabitOut(BaseModel):
    id: int
    habit: str
    frequency: int
    last_used: datetime

    class Config:
        from_attributes = True


class TaskExecutionOut(BaseModel):
    id: int
    command_id: int
    status: str
    result: Optional[str]
    started_at: datetime
    ended_at: Optional[datetime]

    class Config:
        from_attributes = True
