from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel
from typing import Optional, Dict, Any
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
    role: Optional[str] = None  # who is sending: "phone" or "pc"; the message goes to the other side's mailbox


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


# ---------------------------------------------------------------- Phase 12 Part B: live remote view of a PC's browser window
# The phone opens a session for its own PC; the PC's desktop app uploads pictures of that one window and carries out the phone's taps
# (see app/services/signaling_service.py for the rules). Every call is by the signed-in user and only reaches that user's own sessions.


def _fail(exc: signaling_service.RemoteViewError):
    raise HTTPException(status_code=exc.status, detail={"code": exc.code, "message": exc.message})


class InputReq(BaseModel):
    action: str
    x: Optional[float] = None
    y: Optional[float] = None
    delta: Optional[int] = None
    text: Optional[str] = None
    key: Optional[str] = None


@router.get("/ice-servers")
def get_ice_servers(user: User = Depends(get_current_user)):
    """STUN, and TURN when the server has one, for a direct video connection."""
    return {"ice_servers": signaling_service.get_ice_servers()}


@router.post("/stream/start")
async def start_stream(req: StreamStartReq, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The phone opens a remote view of one of its PCs. The PC's desktop app is told, shows its "phone is viewing" banner and starts sending pictures."""
    from app.websocket.manager import manager
    from app.websocket.protocol import build_message

    device = db.query(Device).filter(Device.id == req.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found or not owned by user")
    from app.services import remote_session_service

    if remote_session_service.for_device(device.id) is not None:
        raise HTTPException(
            status_code=409, detail={"code": "busy", "message": "Remote Desktop of this PC is open. End it first."}
        )
    try:
        session = signaling_service.start_session(
            db, user.id, device.id, req.target_window, device_online=manager.has_desktop(device.id)
        )
    except signaling_service.RemoteViewError as exc:
        _fail(exc)
    await manager.send_to_device(
        build_message("remote_view.start", {"session_id": session.session_id, "target_window": session.target_window}),
        device.id,
    )
    return {
        "ok": True,
        "session_id": session.session_id,
        "target_window": session.target_window,
        "ice_servers": signaling_service.get_ice_servers(),
    }


@router.get("/stream/{session_id}")
def stream_state(session_id: str, user: User = Depends(get_current_user)):
    try:
        return signaling_service.session_state(session_id, user.id)
    except signaling_service.RemoteViewError as exc:
        _fail(exc)


@router.post("/stream/{session_id}/frame")
async def upload_frame(session_id: str, request: Request, user: User = Depends(get_current_user)):
    """The PC's picture of the window (a JPEG, body as is). Width and height travel in headers."""
    body = await request.body()
    try:
        seq = signaling_service.push_frame(
            session_id,
            user.id,
            body,
            int(request.headers.get("x-frame-width", 0)),
            int(request.headers.get("x-frame-height", 0)),
        )
    except signaling_service.RemoteViewError as exc:
        _fail(exc)
    return {"ok": True, "seq": seq}


@router.get("/stream/{session_id}/frame")
def download_frame(session_id: str, after: int = 0, user: User = Depends(get_current_user)):
    """The phone asks for the newest picture newer than `after`; 204 when there is none yet."""
    try:
        f = signaling_service.get_frame(session_id, user.id, after)
    except signaling_service.RemoteViewError as exc:
        _fail(exc)
    if f is None:
        return Response(status_code=204)
    return Response(
        content=f["jpeg"],
        media_type="image/jpeg",
        headers={
            "X-Frame-Seq": str(f["seq"]),
            "X-Frame-Width": str(f["width"]),
            "X-Frame-Height": str(f["height"]),
            "Cache-Control": "no-store",
        },
    )


@router.post("/stream/{session_id}/input")
def send_input(session_id: str, req: InputReq, user: User = Depends(get_current_user)):
    """A tap, long press, scroll, text or key from the phone, queued for the PC."""
    try:
        return {
            "ok": True,
            "queued": signaling_service.queue_input(session_id, user.id, req.model_dump(exclude_none=True)),
        }
    except signaling_service.RemoteViewError as exc:
        _fail(exc)


class SettingsReq(BaseModel):
    quality: Optional[str] = None
    mobile_view: Optional[bool] = None


@router.post("/stream/{session_id}/settings")
def stream_settings(session_id: str, req: SettingsReq, user: User = Depends(get_current_user)):
    """Quality and phone-width layout, chosen on the phone; the PC follows them on its next poll."""
    try:
        return {
            "ok": True,
            "settings": signaling_service.update_settings(session_id, user.id, req.model_dump(exclude_none=True)),
        }
    except signaling_service.RemoteViewError as exc:
        _fail(exc)


@router.get("/stream/{session_id}/input")
def pending_input(session_id: str, user: User = Depends(get_current_user)):
    """The PC collects the phone's queued input (each event once)."""
    try:
        return {
            "events": signaling_service.take_inputs(session_id, user.id),
            "settings": signaling_service.current_settings(session_id, user.id),
        }
    except signaling_service.RemoteViewError as exc:
        _fail(exc)


@router.post("/stream/signal")
def relay_signal(req: StreamSignalReq, user: User = Depends(get_current_user)):
    """Offer / answer / ICE candidate for a direct video connection."""
    res = signaling_service.relay_signal(req.session_id, user.id, req.signal_type, req.data, req.role)
    if not res.get("ok"):
        raise HTTPException(status_code=400, detail=res.get("error", "Signal relay failed"))
    return res


@router.get("/stream/{session_id}/signals")
def read_signals(session_id: str, role: str, after: int = 0, user: User = Depends(get_current_user)):
    """The WebRTC messages for one side ("phone" or "pc") newer than `after`. The PC's desktop app reads the phone's offer here and
    answers; the phone reads the answer."""
    try:
        return {
            "signals": signaling_service.take_signals(session_id, user.id, role, after),
            "ice_servers": signaling_service.get_ice_servers(),
        }
    except signaling_service.RemoteViewError as exc:
        _fail(exc)


@router.post("/stream/stop")
async def stop_stream(req: StreamStopReq, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Either side ends it. The PC is told so that its banner goes away and capture stops."""
    from app.websocket.manager import manager
    from app.websocket.protocol import build_message

    session = signaling_service.get_session(req.session_id, user.id)
    device_id = session.device_id if session else None
    ok = signaling_service.end_session(db, req.session_id, user.id)
    if ok and device_id:
        await manager.send_to_device(build_message("remote_view.stop", {"session_id": req.session_id}), device_id)
    return {"ok": ok, "session_id": req.session_id}
