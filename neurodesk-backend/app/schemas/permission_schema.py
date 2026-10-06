from datetime import datetime
from typing import Optional
from pydantic import BaseModel


class PermissionOut(BaseModel):
    category: str
    mode: str

    class Config:
        from_attributes = True


class PermissionUpdate(BaseModel):
    category: str
    mode: str  # ask_every_time | always_allow | deny


class PermissionRequestOut(BaseModel):
    id: int
    command_id: int
    category: str
    risk_level: str
    reason: Optional[str]
    status: str
    created_at: datetime

    class Config:
        from_attributes = True


class PermissionDecision(BaseModel):
    decision: str  # allow_once | always_allow | deny


class AuditLogOut(BaseModel):
    id: int
    action: str
    result: Optional[str]
    category: Optional[str]
    command_id: Optional[int]
    device_id: Optional[int]
    detail: Optional[str]
    created_at: datetime

    class Config:
        from_attributes = True
