"""Remote desktop: /api/remote/* and the socket /ws/remote/{session_id} (see app/services/remote_session_service.py)."""

import asyncio
import json
import time
from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, Header, HTTPException, WebSocket, WebSocketDisconnect
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db, get_user_or_device_owner
from app.api.pairing import device_for_token
from app.database.models import User
from app.schemas import remote_schema as rs
from app.services import remote_session_service as remote
from app.services import selection_service as sel
from app.services import signaling_service

router = APIRouter(prefix="/api/remote", tags=["Remote desktop"])
ws_router = APIRouter()

AUTH_SECONDS = 10
MAX_PHONE_MESSAGE = 64 * 1024
MAX_PC_MESSAGE = 2 * 1024 * 1024  # a screenshot


def _fail(exc: remote.RemoteDesktopError) -> HTTPException:
    return HTTPException(status_code=exc.status, detail={"code": exc.code, "message": exc.message})


@router.post("/connect", response_model=rs.ConnectResponse)
async def connect(req: rs.ConnectRequest, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The phone asks for a session with one of its paired PCs. Nothing is shared until the person at the PC says Yes."""
    try:
        session, token, device = await remote.connect(db, user, req.device_id, req.phone_id)
    except remote.RemoteDesktopError as exc:
        raise _fail(exc)
    return {
        "session_id": session.id,
        "session_token": token,
        "ws_path": f"/ws/remote/{session.id}",
        "code": session.code,
        "expires_at": datetime.fromtimestamp(session.expires_at, timezone.utc).isoformat(),
        "device": remote.device_out(device),
        "ice_servers": signaling_service.get_ice_servers(),
    }


@router.post("/attach", response_model=rs.AttachResponse)
async def attach(
    req: rs.AttachRequest,
    db: Session = Depends(get_db),
    x_device_token: Optional[str] = Header(default=None),
    x_device_id: Optional[int] = Header(default=None),
):
    """The PC takes its side, with its pairing credential. A sign-in token is deliberately not accepted here."""
    device = device_for_token(db, x_device_id, x_device_token) if x_device_id is not None and x_device_token else None
    if device is None:
        raise HTTPException(
            status_code=401,
            detail={"code": "not_paired", "message": "This PC is not paired. Scan its QR code with the phone again."},
        )
    try:
        session, token = remote.attach(req.session_id, device)
    except remote.RemoteDesktopError as exc:
        raise _fail(exc)
    return {
        "session_id": session.id,
        "session_token": token,
        "code": session.code,
        "requester": session.requester,
        "expires_in": max(60, int(session.expires_at - time.time())),
        "phone_id": session.phone_id,
        # the signed-in owner chose (Settings) that their own phones start without the question on this PC
        "auto_approve": sel.get_pref(db, device.user_id, "remote_auto_approve") == "on",
    }


@router.post("/disconnect", response_model=rs.OkResponse)
async def disconnect(req: rs.DisconnectRequest, actor: tuple = Depends(get_user_or_device_owner)):
    """Either side ends it, or the PC says why it cannot start."""
    user, own_device = actor
    try:
        session = remote.owned(req.session_id, user.id, own_device)
    except remote.RemoteDesktopError as exc:
        if exc.code == "not_found":
            return {"ok": True}  # already ended
        raise _fail(exc)
    await remote.end(session, "disconnected", req.reason or "Disconnected.")
    return {"ok": True}


@router.get("/status", response_model=rs.StatusResponse)
async def status(device_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return remote.status(db, user, device_id)
    except remote.RemoteDesktopError as exc:
        raise _fail(exc)


@router.post("/offer", response_model=rs.OkResponse)
async def offer(
    req: rs.OfferRequest, user: User = Depends(get_current_user), x_remote_token: Optional[str] = Header(default=None)
):
    """The phone's offer over HTTP; the answer comes on the socket."""
    try:
        session = remote.owned(req.session_id, user.id)
        if session.side_of(x_remote_token) != "phone":
            raise remote.RemoteDesktopError("bad_token", "The session token is missing or wrong.", 401)
        if session.state != "active":
            raise remote.RemoteDesktopError("not_active", "The PC has not approved remote access.", 409)
    except remote.RemoteDesktopError as exc:
        raise _fail(exc)
    if not await remote.offer(session, req.sdp, req.offer_id):
        raise HTTPException(status_code=409, detail={"code": "pc_unreachable", "message": "The PC is reconnecting."})
    return {"ok": True}


@router.post("/answer", response_model=rs.OkResponse)
async def answer(req: rs.AnswerRequest, x_remote_token: Optional[str] = Header(default=None)):
    """The PC's answer over HTTP, with the PC side's session token."""
    session = remote._sessions.get(req.session_id)
    if session is None or session.side_of(x_remote_token) != "pc":
        raise HTTPException(
            status_code=401, detail={"code": "bad_token", "message": "The session token is missing or wrong."}
        )
    if not await remote.answer(session, req.sdp, req.offer_id):
        raise HTTPException(
            status_code=409, detail={"code": "phone_unreachable", "message": "The phone is reconnecting."}
        )
    return {"ok": True}


@ws_router.websocket("/ws/remote/{session_id}")
async def remote_socket(websocket: WebSocket, session_id: str):
    """The first message must be {"type":"auth","token":<the session token>}; a token in the URL would end up in logs."""
    await websocket.accept()
    try:
        first = await asyncio.wait_for(websocket.receive_text(), AUTH_SECONDS)
        msg = json.loads(first) if len(first) < 2000 else {}
        token = msg.get("token") if isinstance(msg, dict) and msg.get("type") == "auth" else None
    except (asyncio.TimeoutError, ValueError, KeyError):
        await websocket.close(code=remote.CLOSE_UNAUTHORISED)
        return
    except WebSocketDisconnect:
        return
    session, side, code = await remote.join(session_id, token, websocket)
    if session is None:
        await websocket.close(code=code)
        return
    limit = MAX_PHONE_MESSAGE if side == "phone" else MAX_PC_MESSAGE
    try:
        while True:
            raw = await websocket.receive_text()
            if len(raw) > limit:
                await websocket.close(code=1009)
                break
            try:
                message = json.loads(raw)
            except ValueError:
                continue
            await remote.receive(session, side, message)
            if session.state == "ended":
                break
    except (WebSocketDisconnect, RuntimeError, KeyError):
        pass  # closed, by them or by us (RuntimeError), or a binary frame (KeyError)
    finally:
        await remote.leave(session, side, websocket)
