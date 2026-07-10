from pydantic import BaseModel
from typing import Optional
from datetime import datetime

class DeviceCreate(BaseModel):
    device_name: str
    os: str

class DeviceUpdate(BaseModel):
    status: str

class DeviceOut(BaseModel):
    id: int
    user_id: int
    device_name: str
    os: str
    status: str
    last_seen: datetime

    class Config:
        from_attributes = True
