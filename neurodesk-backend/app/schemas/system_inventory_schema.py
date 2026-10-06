from datetime import datetime
from typing import List, Optional
from pydantic import BaseModel


class SystemInventoryIn(BaseModel):
    os_name: Optional[str] = None
    os_version: Optional[str] = None
    architecture: Optional[str] = None
    hostname: Optional[str] = None
    cpu_count: Optional[int] = None
    memory_total_gb: Optional[float] = None
    disk_total_gb: Optional[float] = None
    terminals: List[str] = []
    installed_applications: List[str] = []


class SystemInventoryOut(BaseModel):
    device_id: int
    os_name: Optional[str]
    os_version: Optional[str]
    architecture: Optional[str]
    hostname: Optional[str]
    cpu_count: Optional[int]
    memory_total_gb: Optional[str]
    disk_total_gb: Optional[str]
    terminals: List[str]
    installed_applications: List[str]
    updated_at: Optional[datetime]

    class Config:
        from_attributes = True
