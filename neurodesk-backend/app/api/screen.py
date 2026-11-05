from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from typing import Optional, Dict, Any, List
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Device
from app.schemas.master_schemas import ScreenCapture, ScreenOCR
from app.services.dispatch_service import create_and_dispatch
from app.services import signaling_service
from app.tools import registry

router = APIRouter(prefix="/screen", tags=["Screen"])


class StreamStartReq(BaseModel):
    device_id: int
    target_window: Optional[str] = "browser"


class StreamSignalReq(BaseModel):
    session_id: str
    signal_type: str  # "offer", "answer", "ice_candidate"
    data: Dict[str, Any]


class StreamStopReq(BaseModel):
    session_id: str


@router.post("/capture")
async def capture_screen(data: ScreenCapture, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Screenshot of the PC's screen, through the same registry template, permission check and queue as the chat."""
    device = db.query(Device).filter(Device.id == data.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    label, plan = registry.build("screenshot.desktop", {})
    command = await create_and_dispatch(db, user, device.id, label, plan)
    return {"status": command.status, "command_id": command.id}


@router.post("/read-text")
def read_text(data: ScreenOCR, user: User = Depends(get_current_user)):
    # Reading text off the screen (OCR) is not built yet. Saying so beats queueing a task that can never run.
    raise HTTPException(status_code=501, detail="Reading text from the screen is not available yet.")


@router.get("/status")
def screen_status(user: User = Depends(get_current_user)):
    return {"status": "active"}


# ---------------------------------------------------------------- Phase 12 Part B: Live Remote View Signaling

@router.get("/ice-servers")
def get_ice_servers(user: User = Depends(get_current_user)):
    """Returns STUN/TURN configurations for direct peer-to-peer WebRTC video and tap streaming."""
    return {"ice_servers": signaling_service.get_ice_servers()}


@router.post("/stream/start")
def start_stream(req: StreamStartReq, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Initiates a live remote viewing session for the paired device and browser window."""
    device = db.query(Device).filter(Device.id == req.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    
    session = signaling_service.start_session(db, user.id, device.id, req.target_window)
    return {
        "ok": True,
        "session_id": session.session_id,
        "target_window": session.target_window,
        "ice_servers": signaling_service.get_ice_servers()
    }


@router.post("/stream/signal")
def relay_signal(req: StreamSignalReq, user: User = Depends(get_current_user)):
    """Relays WebRTC SDP or ICE candidates between the mobile phone and desktop agent."""
    res = signaling_service.relay_signal(req.session_id, str(user.id), req.signal_type, req.data)
    if not res.get("ok"):
        raise HTTPException(status_code=400, detail=res.get("error", "Signal relay failed"))
    return res


@router.post("/stream/stop")
def stop_stream(req: StreamStopReq, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Ends the live remote viewing session and logs termination to the audit log."""
    ok = signaling_service.end_session(db, req.session_id, user.id)
    return {"ok": ok, "session_id": req.session_id}
