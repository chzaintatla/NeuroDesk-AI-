"""Live remote view of a PC's browser window, set up and carried by the server (Phase 12 Part B).

The phone opens a session for one of its own PCs; the PC's desktop app answers by uploading pictures of that one browser window
and carrying out the taps the phone sends. Here that is a small, strictly checked relay:
  * a session belongs to one user and one PC; only that user can touch it, and one PC has one session at a time;
  * pictures go phone-ward only from the PC's side and taps PC-ward only from the phone's side, size-limited and validated;
  * it ends after 15 minutes without activity, when stopped from either side, or when the PC goes offline;
  * every start and end is in the audit log.
WebRTC (a direct video connection with STUN / TURN, `get_ice_servers`) can replace the picture relay later; its offer / answer /
candidate relay is here already."""

import hashlib
import hmac
import base64
import time
import uuid
from collections import deque
from typing import Any, Deque, Dict, List, Optional

from sqlalchemy.orm import Session

from app.core.config import settings

DEFAULT_ICE_SERVERS = [{"urls": "stun:stun.l.google.com:19302"}, {"urls": "stun:stun1.l.google.com:19302"}]
SESSION_IDLE_TIMEOUT_SECONDS = 15 * 60
MAX_FRAME_BYTES = 1_500_000
MAX_QUEUED_INPUTS = 200
ALLOWED_ACTIONS = {"tap", "double_tap", "right_click", "long_press", "scroll", "text", "key"}
ALLOWED_KEYS = {
    "enter",
    "backspace",
    "tab",
    "escape",
    "esc",
    "delete",
    "up",
    "down",
    "left",
    "right",
    "home",
    "end",
    "pageup",
    "pagedown",
    "space",
    "ctrl+a",
    "ctrl+c",
    "ctrl+v",
    "ctrl+l",
    "ctrl+r",
    "ctrl+f",
    "ctrl+t",
    "ctrl+w",
    "ctrl+z",
    "ctrl+x",
    "f5",
    "alt+left",
    "alt+right",
    "ctrl+=",
    "ctrl+-",
    "ctrl+0",
}
MAX_TEXT = 500


class RemoteViewError(Exception):
    def __init__(self, code: str, message: str, status: int = 400):
        super().__init__(message)
        self.code, self.message, self.status = code, message, status


class RemoteViewSession:
    def __init__(self, session_id: str, user_id: int, device_id: int, target_window: Optional[str] = None):
        self.session_id, self.user_id, self.device_id = session_id, user_id, device_id
        self.target_window = target_window or "browser"
        self.status = "active"
        self.created_at = self.last_activity_at = time.time()
        self.offer_sdp: Optional[str] = None
        self.answer_sdp: Optional[str] = None
        self.candidates: List[Dict[str, Any]] = []
        self.signals: Deque[dict] = deque()  # WebRTC messages for either side, each once per reader (by seq)
        self.signal_seq = 0
        self.frame: Optional[bytes] = None
        self.frame_seq = 0
        self.frame_size = (0, 0)
        self.frame_at = 0.0
        self.inputs: Deque[dict] = deque(maxlen=MAX_QUEUED_INPUTS)
        self.settings: Dict[str, Any] = {
            "quality": "normal",
            "mobile_view": False,
        }  # chosen on the phone, followed by the PC
        self.ended_reason: Optional[str] = None

    def touch(self):
        self.last_activity_at = time.time()

    def is_expired(self) -> bool:
        return (time.time() - self.last_activity_at) > SESSION_IDLE_TIMEOUT_SECONDS


_active_sessions: Dict[str, RemoteViewSession] = {}


# ---------------------------------------------------------------- ICE servers (STUN, and TURN for networks that block direct paths)


def get_ice_servers() -> List[Dict[str, Any]]:
    """STUN always; TURN when configured (TURN_URLS, with a fixed login, or with TURN_SHARED_SECRET for coturn's time-limited logins)."""
    servers = list(DEFAULT_ICE_SERVERS)
    urls = [u.strip() for u in (settings.TURN_URLS or "").split(",") if u.strip()]
    if urls:
        if settings.TURN_SHARED_SECRET:
            expiry = int(time.time()) + 3600
            user = f"{expiry}:neurodesk"
            cred = base64.b64encode(
                hmac.new(settings.TURN_SHARED_SECRET.encode(), user.encode(), hashlib.sha1).digest()
            ).decode()
            servers.append({"urls": urls, "username": user, "credential": cred})
        elif settings.TURN_USERNAME and settings.TURN_CREDENTIAL:
            servers.append({"urls": urls, "username": settings.TURN_USERNAME, "credential": settings.TURN_CREDENTIAL})
    return servers


# ---------------------------------------------------------------- sessions


def _audit(db: Session, user_id: int, device_id: int, action: str, detail: str) -> None:
    from app.security import permission_service

    try:
        permission_service.log_audit(
            db, user_id, action, result="allowed", category="remote_view", device_id=device_id, detail=detail
        )
    except Exception:
        db.rollback()


def _live(session_id: str, user_id: int) -> RemoteViewSession:
    s = _active_sessions.get(session_id)
    if s is None or s.user_id != user_id:
        raise RemoteViewError(
            "not_found", "That remote view is not open.", 404
        )  # someone else's session looks the same as none
    if s.is_expired():
        raise RemoteViewError("expired", "That remote view ended after 15 minutes without use.", 410)
    return s


def start_session(
    db: Session, user_id: int, device_id: int, target_window: Optional[str] = None, device_online: bool = True
) -> RemoteViewSession:
    if target_window not in (None, "browser"):
        raise RemoteViewError("unsupported", "Only a browser window can be shared for now.")
    if not device_online:
        raise RemoteViewError("pc_offline", "The PC is not connected. Start NeuroDesk on it first.", 409)
    for s in list(_active_sessions.values()):
        if s.device_id == device_id:
            if s.is_expired():
                end_session(db, s.session_id, s.user_id, "idle_timeout")
            else:
                raise RemoteViewError("busy", "A remote view of this PC is already open. End it first.", 409)
    session = RemoteViewSession(f"rv_{uuid.uuid4().hex[:16]}", user_id, device_id, target_window)
    _active_sessions[session.session_id] = session
    _audit(db, user_id, device_id, "remote_view_start", f"Remote view started for the {session.target_window} window")
    return session


def get_session(session_id: str, user_id: Optional[int] = None) -> Optional[RemoteViewSession]:
    s = _active_sessions.get(session_id)
    if s is None or (user_id is not None and s.user_id != user_id) or s.is_expired():
        return None
    return s


def end_session(db: Session, session_id: str, user_id: int, reason: str = "user_stopped") -> bool:
    s = _active_sessions.get(session_id)
    if s is None or s.user_id != user_id:
        return False
    _active_sessions.pop(session_id, None)
    s.status, s.ended_reason, s.frame = "ended", reason, None
    _audit(
        db,
        user_id,
        s.device_id,
        "remote_view_end",
        f"Remote view ended ({reason}) after {int(time.time() - s.created_at)}s",
    )
    return True


def current_settings(session_id: str, user_id: int) -> dict:
    s = _live(session_id, user_id)
    return {**s.settings, **QUALITY[s.settings["quality"]]}


def session_state(session_id: str, user_id: int) -> dict:
    s = _live(session_id, user_id)
    return {
        "session_id": s.session_id,
        "device_id": s.device_id,
        "status": s.status,
        "has_frame": s.frame is not None,
        "frame_seq": s.frame_seq,
        "frame_age_ms": int((time.time() - s.frame_at) * 1000) if s.frame_at else None,
        "pending_inputs": len(s.inputs),
        "idle_seconds": int(time.time() - s.last_activity_at),
    }


# ---------------------------------------------------------------- pictures (PC -> phone) and taps (phone -> PC)


def push_frame(session_id: str, user_id: int, jpeg: bytes, width: int, height: int) -> int:
    s = _live(session_id, user_id)
    if not jpeg or len(jpeg) > MAX_FRAME_BYTES or jpeg[:3] != b"\xff\xd8\xff":
        raise RemoteViewError("bad_frame", "That is not a picture the relay accepts (a JPEG of at most 1.5 MB).")
    s.frame, s.frame_size, s.frame_at = jpeg, (int(width), int(height)), time.time()
    s.frame_seq += (
        1  # a picture from the PC is not "use": only the phone looking at it or tapping keeps the session alive
    )
    return s.frame_seq


def get_frame(session_id: str, user_id: int, after_seq: int = 0) -> Optional[dict]:
    s = _live(session_id, user_id)
    s.touch()  # the phone is looking
    if s.frame is None or s.frame_seq <= after_seq:
        return None
    return {"seq": s.frame_seq, "jpeg": s.frame, "width": s.frame_size[0], "height": s.frame_size[1]}


def clean_input(event: dict) -> dict:
    """A tap, long press, scroll, text or key from the phone, checked field by field. Anything else is refused."""
    action = str(event.get("action") or "")
    if action not in ALLOWED_ACTIONS:
        raise RemoteViewError("bad_input", "Unknown input.")
    out: Dict[str, Any] = {"action": action}
    if action in ("tap", "double_tap", "right_click", "long_press", "scroll"):
        try:
            x, y = float(event.get("x", 0.5)), float(event.get("y", 0.5))
        except (TypeError, ValueError):
            raise RemoteViewError("bad_input", "A tap needs x and y between 0 and 1.")
        if not (0.0 <= x <= 1.0 and 0.0 <= y <= 1.0):
            raise RemoteViewError("bad_input", "A tap needs x and y between 0 and 1.")
        out.update(x=x, y=y)
        if action == "scroll":
            try:
                out["delta"] = max(-1200, min(1200, int(event.get("delta", -120))))
            except (TypeError, ValueError):
                raise RemoteViewError("bad_input", "Scroll needs a number.")
    elif action == "text":
        text = event.get("text")
        if not isinstance(text, str) or not text or len(text) > MAX_TEXT:
            raise RemoteViewError("bad_input", f"Text must be 1 to {MAX_TEXT} characters.")
        out["text"] = text
    else:
        key = str(event.get("key") or "").lower()
        if key not in ALLOWED_KEYS:
            raise RemoteViewError("bad_input", "That key is not allowed.")
        out["key"] = key
    return out


def queue_input(session_id: str, user_id: int, event: dict) -> int:
    s = _live(session_id, user_id)
    cleaned = clean_input(event)
    s.touch()
    s.inputs.append(cleaned)
    return len(s.inputs)


QUALITY = {
    "low": {"max_width": 480, "jpeg_quality": 45},
    "normal": {"max_width": 720, "jpeg_quality": 60},
    "high": {"max_width": 1080, "jpeg_quality": 75},
}


def update_settings(session_id: str, user_id: int, changes: dict) -> dict:
    """Quality (low / normal / high: smaller pictures for slow mobile data) and the phone-width layout of the browser window."""
    s = _live(session_id, user_id)
    if "quality" in changes:
        if changes["quality"] not in QUALITY:
            raise RemoteViewError("bad_setting", "Quality is low, normal or high.")
        s.settings["quality"] = changes["quality"]
    if "mobile_view" in changes:
        s.settings["mobile_view"] = bool(changes["mobile_view"])
    s.touch()
    return {**s.settings, **QUALITY[s.settings["quality"]]}


def take_inputs(session_id: str, user_id: int) -> List[dict]:
    s = _live(session_id, user_id)
    out = list(s.inputs)
    s.inputs.clear()
    return out


# ---------------------------------------------------------------- WebRTC signalling (for a direct video connection later)

MAX_SIGNALS = 150  # offer + answer + candidates of one connection, with room for a retry


def relay_signal(
    session_id: str, user_id: int, signal_type: str, data: Dict[str, Any], role: Optional[str] = None
) -> Dict[str, Any]:
    """Keeps an offer / answer / candidate and, when the sender says which side it is (`role`: "phone" or "pc"), puts it in the other
    side's mailbox (see take_signals). Only the fields of a WebRTC message are kept, size-limited."""
    try:
        s = _live(session_id, user_id)
    except RemoteViewError as exc:
        return {"ok": False, "error": exc.message}
    if signal_type not in ("offer", "answer", "ice_candidate"):
        return {"ok": False, "error": "Unknown signal."}
    if role not in (None, "phone", "pc"):
        return {"ok": False, "error": "Unknown side."}
    s.touch()
    if signal_type in ("offer", "answer"):
        sdp = str(data.get("sdp") or "")[:20000]
        if signal_type == "offer":
            s.offer_sdp = sdp
        else:
            s.answer_sdp = sdp
        clean: Dict[str, Any] = {"sdp": sdp}
    else:
        clean = {k: data.get(k) for k in ("candidate", "sdpMid", "sdpMLineIndex")}
        clean["candidate"] = str(clean.get("candidate") or "")[:1000]
        if len(s.candidates) < 100:
            s.candidates.append(clean)
    if role:
        s.signal_seq += 1
        s.signals.append(
            {"seq": s.signal_seq, "to": "pc" if role == "phone" else "phone", "type": signal_type, "data": clean}
        )
        while len(s.signals) > MAX_SIGNALS:
            s.signals.popleft()
    return {"ok": True, "session_id": session_id, "signal_type": signal_type, "status": s.status}


def take_signals(session_id: str, user_id: int, role: str, after: int = 0) -> List[dict]:
    """The offer / answer / candidates addressed to `role` that are newer than `after` (the caller remembers the last seq it saw)."""
    s = _live(session_id, user_id)
    if role not in ("phone", "pc"):
        raise RemoteViewError("bad_side", "The side is phone or pc.")
    if role == "phone":
        s.touch()  # the phone is waiting for its answer
    return [dict(x) for x in s.signals if x["to"] == role and x["seq"] > after]


def sweep_expired_sessions(db: Session) -> int:
    expired = [s for s in _active_sessions.values() if s.is_expired()]
    for s in expired:
        end_session(db, s.session_id, s.user_id, "idle_timeout_15m")
    return len(expired)
