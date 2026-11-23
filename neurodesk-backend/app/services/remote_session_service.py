"""Remote desktop sessions: who may signal to whom.

The server introduces a paired phone and PC and relays their signalling; video and input normally go straight between them,
encrypted (WebRTC). It cannot grant control: the PC's agent asks the person at the PC and only their Yes starts anything.

A session has two secrets, one per side, of which only hashes are kept:
  * the phone's is returned by /connect, to the signed-in owner of a paired PC;
  * the PC's only by /attach, which needs that PC's pairing credential (a sign-in alone is not enough).
Like the browser remote view, sessions live in this process's memory: run one worker (docs/remote-desktop/README.md)."""

import asyncio
import hashlib
import hmac
import json
import logging
import secrets
import time
import uuid
from typing import Dict, Optional, Tuple

from sqlalchemy.orm import Session

from app.database.db import SessionLocal
from app.database.models import Command, Device, ExecutionEvent, TaskExecution, User
from app.schemas.remote_schema import clean_event
from app.security import permission_service
from app.services import signaling_service
from app.websocket.manager import manager
from app.websocket.protocol import build_message

log = logging.getLogger("neurodesk.remote")

MAX_SESSION_SECONDS = 4 * 60 * 60
ATTACH_SECONDS = 60  # the PC has this long to answer a connect
AWAY_SECONDS = 150  # a side that is gone longer ends it (the agent allows 120)
MAX_EVENTS_PER_SECOND = 300
SIDES = ("phone", "pc")
CLOSE_ENDED, CLOSE_UNAUTHORISED, CLOSE_REVOKED, CLOSE_NOT_FOUND = 4410, 4401, 4403, 4404

FROM_PC = {
    "connection_status",
    "result",
    "confirmation_required",
    "cursor",
    "pong",
    "answer",
    "candidate",
    "webrtc_error",
    "session_end",
    "audit",
}
AUDIT_ACTIONS = {
    "remote_approval_asked",
    "remote_approved",
    "remote_denied",
    "remote_ended",
    "agent_pause",
    "agent_resume",
    "agent_stop",
    "control_mode_change",
    "confirm_approved",
    "confirm_refused",
    "window_switch",
    "window_action",
    "app_open",
    "app_close",
    "browser_action",
    "monitor_select",
    "screenshot_request",
}


class RemoteDesktopError(Exception):
    def __init__(self, code: str, message: str, status: int = 400):
        super().__init__(message)
        self.code, self.message, self.status = code, message, status


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


class RemoteDesktopSession:
    def __init__(self, user: User, device: Device):
        now = time.time()
        self.id = f"rd_{uuid.uuid4().hex}"
        self.user_id, self.device_id = user.id, device.id
        self.requester = str(user.email or user.name or "")[:120]
        self.phone_id = ""  # the phone's own secret, handed only to the PC that is trusted by it (never logged)
        self.code = f"{secrets.randbelow(10000):04d}"
        self.created_at, self.expires_at = now, now + MAX_SESSION_SECONDS
        self.state = "waiting_for_pc"
        self.hashes: Dict[str, str] = {}
        self.sockets: Dict[str, object] = {}
        self.seen = {"phone": now, "pc": now}
        self.pc_attached = False
        self.last_status: dict = {}
        self._rate = {side: (0.0, 0) for side in SIDES}
        self._send = {side: asyncio.Lock() for side in SIDES}

    def new_token(self, side: str) -> str:
        token = secrets.token_urlsafe(32)
        self.hashes[side] = _hash(token)
        return token

    def side_of(self, token) -> Optional[str]:
        if not isinstance(token, str) or not token.isascii() or not 20 <= len(token) <= 200:
            return None
        digest = _hash(token)
        return next((side for side, h in self.hashes.items() if hmac.compare_digest(h, digest)), None)

    def allow(self, side: str) -> bool:
        now = time.monotonic()
        since, count = self._rate[side]
        self._rate[side] = (now, 1) if now - since >= 1 else (since, count + 1)
        return self._rate[side][1] <= MAX_EVENTS_PER_SECOND

    async def send(self, side: str, message: dict) -> bool:
        ws = self.sockets.get(side)
        if ws is None:
            return False
        try:
            async with self._send[side]:  # two tasks may not write to one socket at once
                await asyncio.wait_for(ws.send_text(json.dumps(message)), 10)
            return True
        except Exception:
            return False


_sessions: Dict[str, RemoteDesktopSession] = {}


def audit(session: RemoteDesktopSession, action: str, detail: str = "", result: str = "allowed") -> None:
    db = SessionLocal()
    try:
        permission_service.log_audit(
            db,
            session.user_id,
            action,
            result=result,
            category="remote_desktop",
            device_id=session.device_id,
            detail=f"{session.id[:15]} {detail}".strip()[:300],
        )
    except Exception:
        db.rollback()
        log.exception("could not write the remote desktop audit log")
    finally:
        db.close()


def owned(session_id: str, user_id: int, device_id: Optional[int] = None) -> RemoteDesktopSession:
    s = _sessions.get(session_id)
    if s is None or s.user_id != user_id or (device_id is not None and s.device_id != device_id):
        raise RemoteDesktopError(
            "not_found", "That remote desktop session is not open.", 404
        )  # someone else's looks like none
    if time.time() > s.expires_at:
        raise RemoteDesktopError("expired", "That remote desktop session has expired.", 410)
    return s


def for_device(device_id: int) -> Optional[RemoteDesktopSession]:
    return next((s for s in _sessions.values() if s.device_id == device_id), None)


# ---------------------------------------------------------------- REST


async def connect(
    db: Session, user: User, device_id: int, phone_id: Optional[str] = None
) -> Tuple[RemoteDesktopSession, str, Device]:
    await sweep()
    device = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
    if device is None:
        raise RemoteDesktopError("not_found", "Device not found.", 404)
    if device.revoked_at is not None or not device.token_hash:
        raise RemoteDesktopError(
            "not_paired", "Pair this PC with the phone (QR code) before using Remote Desktop.", 403
        )
    if not manager.has_desktop(device.id):
        raise RemoteDesktopError("pc_offline", "The PC is not connected. Start NeuroDesk on it first.", 409)
    if any(v.device_id == device.id and not v.is_expired() for v in list(signaling_service._active_sessions.values())):
        raise RemoteDesktopError("busy", "The browser remote view of this PC is open. End it first.", 409)
    old = for_device(device.id)
    if old is not None:
        if old.sockets.get("phone") is not None:
            raise RemoteDesktopError("busy", "A remote desktop session of this PC is already open.", 409)
        await end(old, "replaced", "The phone started a new session.")  # e.g. the app was restarted; the PC asks again
    session = RemoteDesktopSession(user, device)
    session.phone_id = phone_id or ""
    token = session.new_token("phone")
    _sessions[session.id] = session
    audit(session, "remote_connect", "the phone asked for remote access", "asked")
    await manager.send_to_kind(
        build_message("remote_desktop.start", {"session_id": session.id}), device.id, "desktop", "unknown"
    )
    return session, token, device


def attach(session_id: str, device: Device) -> Tuple[RemoteDesktopSession, str]:
    s = owned(session_id, device.user_id, device.id)
    if s.pc_attached:
        raise RemoteDesktopError("already_attached", "The PC is already in that session.", 409)
    s.pc_attached = True  # one attach per session: a second caller cannot swap the PC's token
    return s, s.new_token("pc")


def status(db: Session, user: User, device_id: int) -> dict:
    device = db.query(Device).filter(Device.id == device_id, Device.user_id == user.id).first()
    if device is None:
        raise RemoteDesktopError("not_found", "Device not found.", 404)
    s = for_device(device.id)
    session = None
    if s is not None and s.user_id == user.id:
        session = {
            "session_id": s.id,
            "state": s.state,
            "phone_connected": "phone" in s.sockets,
            "pc_connected": "pc" in s.sockets,
            "expires_in": max(0, int(s.expires_at - time.time())),
            "last_status": s.last_status,
        }
    return {
        "device": device_out(device),
        "online": manager.has_desktop(device.id),
        "paired": bool(device.token_hash) and device.revoked_at is None,
        "session": session,
        "tasks": tasks(db, user.id, device.id),
    }


def device_out(device: Device) -> dict:
    return {"id": device.id, "name": device.device_name or "PC", "os": device.os or ""}


def tasks(db: Session, user_id: int, device_id: int) -> list:
    """What the AI has running or waiting on this PC, and the newest failure, for the phone's activity panel."""
    from app.services.dispatch_service import ACTIVE

    mine = db.query(Command).filter(Command.user_id == user_id, Command.device_id == device_id)
    rows = mine.filter(Command.status.in_(ACTIVE)).order_by(Command.id.desc()).limit(10).all()
    newest = mine.order_by(Command.id.desc()).first()
    if newest is not None and newest.status == "failed":
        rows.append(newest)
    out = []
    for c in rows:
        try:
            plan = json.loads(c.execution_plan or "{}")
        except ValueError:
            plan = {}
        event = (
            db.query(ExecutionEvent)
            .filter(ExecutionEvent.command_id == c.id)
            .order_by(ExecutionEvent.id.desc())
            .first()
        )
        item = {
            "id": c.id,
            "title": (c.command or "")[:120],
            "status": c.status,
            "action": (event.message if event else "") or "",
            "conversation_id": c.conversation_id,
        }
        purpose = plan.get("purpose") if isinstance(plan.get("purpose"), dict) else {}
        steps = plan.get("step_details")
        if purpose.get("kind") == "ui_loop":
            from app.services.ui_loop import MAX_STEPS

            item.update(step=int((purpose.get("state") or {}).get("step", 0)) + 1, total=MAX_STEPS)
        elif isinstance(steps, list) and len(steps) > 1:
            item["total"] = len(steps)
        if c.status == "failed":
            run = db.query(TaskExecution).filter(TaskExecution.command_id == c.id).first()
            text = (run.result if run else "") or ""
            try:
                text = str(json.loads(text).get("error") or "")
            except (ValueError, AttributeError):
                pass
            item["error"] = (text.strip() or "The task failed.")[:300]
        out.append(item)
    return out


async def offer(session: RemoteDesktopSession, sdp: str, offer_id: Optional[str]) -> bool:
    data = {
        "sdp": sdp,
        "offer_id": offer_id,
        "ice_servers": signaling_service.get_ice_servers(),
    }  # fresh: TURN logins expire
    return await session.send("pc", {"type": "offer", "data": data})


async def answer(session: RemoteDesktopSession, sdp: str, offer_id: Optional[str]) -> bool:
    return await session.send("phone", {"type": "answer", "data": {"sdp": sdp, "offer_id": offer_id}})


# ---------------------------------------------------------------- ending


async def end(
    session: RemoteDesktopSession, reason: str, message: str = "Remote access ended.", said_by: Optional[str] = None
) -> None:
    if _sessions.pop(session.id, None) is None:
        return
    session.state = "ended"
    code = CLOSE_REVOKED if reason == "revoked" else CLOSE_ENDED
    for side in SIDES:
        ws = session.sockets.get(side)
        if ws is None:
            continue
        if side != said_by:
            await session.send(side, {"type": "session_end", "data": {"reason": reason, "message": message}})
        session.sockets.pop(side, None)
        try:
            await ws.close(code=code)
        except Exception:
            pass
    session.hashes.clear()
    audit(session, "remote_disconnect", f"{reason} after {int(time.time() - session.created_at)}s")
    await manager.send_to_kind(
        build_message("remote_desktop.stop", {"session_id": session.id}), session.device_id, "desktop", "unknown"
    )


async def end_for_device(device_id: int, reason: str, message: str) -> None:
    for s in [s for s in _sessions.values() if s.device_id == device_id]:
        await end(s, reason, message)


async def sweep() -> None:
    now = time.time()
    for s in list(_sessions.values()):
        if now > s.expires_at:
            await end(s, "expired", "The session reached its time limit.")
        elif not s.pc_attached and now - s.created_at > ATTACH_SECONDS:
            await end(s, "no_answer", "The PC did not respond. Is NeuroDesk up to date and running there?")
        elif "phone" not in s.sockets and now - s.seen["phone"] > AWAY_SECONDS:
            await end(s, "phone_away", "The phone was away for too long.")
        elif s.pc_attached and "pc" not in s.sockets and now - s.seen["pc"] > AWAY_SECONDS:
            await end(s, "pc_away", "The PC lost the connection.")


# ---------------------------------------------------------------- the socket


async def join(session_id: str, token, ws) -> Tuple[Optional[RemoteDesktopSession], str, int]:
    """(session, side, close code when refused)."""
    s = _sessions.get(session_id)
    if s is None:
        return None, "", CLOSE_NOT_FOUND
    side = s.side_of(token)
    if side is None or time.time() > s.expires_at:
        return None, "", CLOSE_UNAUTHORISED
    db = SessionLocal()
    try:
        device = db.query(Device).filter(Device.id == s.device_id, Device.user_id == s.user_id).first()
        paired = device is not None and device.revoked_at is None and bool(device.token_hash)
    finally:
        db.close()
    if not paired:
        await end(s, "revoked", "This PC's pairing was revoked.")
        return None, "", CLOSE_REVOKED
    old, s.sockets[side] = s.sockets.get(side), ws  # a reconnect replaces the socket it lost
    s.seen[side] = time.time()
    if old is not None:
        try:
            await old.close(code=1012)
        except Exception:
            pass
    if side == "pc":
        s.pc_attached = True
        if s.state == "waiting_for_pc":
            s.state = "awaiting_approval"
    other = "pc" if side == "phone" else "phone"
    await s.send(
        side,
        {
            "type": "ready",
            "data": {
                "session_id": s.id,
                "side": side,
                "state": s.state,
                "peer_connected": other in s.sockets,
                "ice_servers": signaling_service.get_ice_servers(),
                "expires_in": max(0, int(s.expires_at - time.time())),
            },
        },
    )
    if side == "phone" and s.last_status:
        await s.send("phone", {"type": "connection_status", "data": s.last_status})
    await s.send(other, {"type": "peer", "data": {"connected": True}})
    return s, side, 0


async def leave(session: RemoteDesktopSession, side: str, ws) -> None:
    if session.sockets.get(side) is not ws:
        return
    session.sockets.pop(side, None)
    session.seen[side] = time.time()
    await session.send("pc" if side == "phone" else "phone", {"type": "peer", "data": {"connected": False}})


async def receive(session: RemoteDesktopSession, side: str, message) -> None:
    if _sessions.get(session.id) is not session:
        return
    if time.time() > session.expires_at:
        await end(session, "expired", "The session reached its time limit.")
        return
    session.seen[side] = time.time()
    kind = message.get("type") if isinstance(message, dict) else None
    if not isinstance(kind, str):
        return
    if not session.allow(side) and kind not in ("agent_stop", "agent_pause", "mouse_up", "key_up", "session_end"):
        return
    if side == "phone":
        await _from_phone(session, message)
    elif kind in FROM_PC:
        await _from_pc(session, kind, message)


async def _from_phone(session: RemoteDesktopSession, raw: dict) -> None:
    event = clean_event(raw)
    if event is None:
        await session.send(
            "phone",
            {
                "type": "result",
                "data": {
                    "event": raw["type"][:40],
                    "ok": False,
                    "code": "bad_event",
                    "error": "That event is not valid.",
                },
            },
        )
        return
    kind = event["type"]
    if kind == "session_end":
        await end(session, "phone_disconnected", "Disconnected.", said_by="phone")
        return
    if kind == "offer":
        delivered = await offer(session, event["data"]["sdp"], event["data"].get("offer_id"))
    else:
        if kind == "agent_stop":
            await _cancel_ai_tasks(session)  # first: the report of a step the PC is ending must not start the next one
        delivered = await session.send("pc", event)
    if kind == "ping":
        await session.send("phone", {"type": "pong", "data": {**event["data"], "via": "server", "pc": delivered}})
    elif not delivered and kind not in ("mouse_move", "candidate", "connection_status"):
        body = {
            "type": "result",
            "data": {
                "event": kind,
                "ok": False,
                "code": "pc_unreachable",
                "error": "The PC is reconnecting. Try again in a moment.",
            },
        }
        if "id" in event:
            body["id"] = event["id"]
        await session.send("phone", body)


async def _from_pc(session: RemoteDesktopSession, kind: str, message: dict) -> None:
    data = message.get("data") if isinstance(message.get("data"), dict) else {}
    if kind == "audit":
        action = data.get("action")
        if isinstance(action, str) and action in AUDIT_ACTIONS:
            audit(
                session,
                action,
                str(data.get("detail") or "")[:200],
                "denied" if action in ("remote_denied", "confirm_refused") else "allowed",
            )
        return
    if kind == "session_end":
        await end(
            session,
            str(data.get("reason") or "ended")[:40],
            str(data.get("message") or "Remote access ended.")[:300],
            said_by="pc",
        )
        return
    if kind == "connection_status":
        session.last_status = data
        if data.get("state") in ("awaiting_approval", "active"):
            session.state = data["state"]
    out = {"type": kind, "data": data}
    if isinstance(message.get("id"), str):
        out["id"] = message["id"][:40]
    await session.send("phone", out)


async def _cancel_ai_tasks(session: RemoteDesktopSession) -> None:
    from app.services import dispatch_service

    db = SessionLocal()
    try:
        ids = await dispatch_service.cancel_active(db, session.device_id)
        audit(session, "remote_ai_stopped", f"cancelled {len(ids)} task(s)")
    except Exception:
        db.rollback()
        log.exception("could not cancel the AI's tasks")
    finally:
        db.close()
