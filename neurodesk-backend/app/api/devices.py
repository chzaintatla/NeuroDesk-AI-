from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.database.models import User, Device
from app.schemas.device_schema import DeviceCreate, DeviceUpdate, DeviceOut

router = APIRouter(
    prefix="/devices",
    tags=["Devices"]
)

@router.post("/register", response_model=DeviceOut)
def register_device(device_in: DeviceCreate, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    new_device = Device(
        user_id=current_user.id,
        device_name=device_in.device_name,
        os=device_in.os,
        status="online",
        last_seen=datetime.utcnow()
    )
    db.add(new_device)
    db.commit()
    db.refresh(new_device)
    return new_device

@router.get("/", response_model=list[DeviceOut])
def get_devices(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return db.query(Device).filter(Device.user_id == current_user.id).all()

@router.get("/{id}", response_model=DeviceOut)
def get_device(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    return device

@router.put("/{id}", response_model=DeviceOut)
def update_device_status(id: int, device_update: DeviceUpdate, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    device.status = device_update.status
    device.last_seen = datetime.utcnow()
    db.commit()
    db.refresh(device)
    return device

@router.delete("/{id}")
def delete_device(id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    device = db.query(Device).filter(Device.id == id, Device.user_id == current_user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    db.delete(device)
    db.commit()
    return {"message": "Device deleted"}

@router.get("/status/all")
def get_devices_status(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    devices = db.query(Device).filter(Device.user_id == current_user.id).all()
    return [{"id": d.id, "status": d.status, "last_seen": d.last_seen} for d in devices]
