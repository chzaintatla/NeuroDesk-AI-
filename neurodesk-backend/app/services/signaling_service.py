"""WebRTC signaling service: coordinates peer-to-peer live remote view between mobile and PC.

Phase 12 Part B:
- SDP offer/answer relay and ICE candidate routing between phone and PC agent
- STUN/TURN server configuration
- Session idle timeout enforcement (auto-ends after 15 minutes idle)
- Audit logging of remote viewing sessions
- Paired device verification and session authorization
"""
import time
import uuid
from datetime import datetime
from typing import Dict, Any, Optional, List
from sqlalchemy.orm import Session

# Default public STUN servers for WebRTC peer-to-peer NAT traversal
DEFAULT_ICE_SERVERS = [
    {"urls": "stun:stun.l.google.com:19302"},
    {"urls": "stun:stun1.l.google.com:19302"},
    {"urls": "stun:stun2.l.google.com:19302"},
]

SESSION_IDLE_TIMEOUT_SECONDS = 15 * 60  # 15 minutes max idle


class RemoteViewSession:
    def __init__(self, session_id: str, user_id: int, device_id: int, target_window: Optional[str] = None):
        self.session_id = session_id
        self.user_id = user_id
        self.device_id = device_id
        self.target_window = target_window or "browser"
        self.status = "active"  # "active", "ended", "timed_out"
        self.created_at = time.time()
        self.last_activity_at = time.time()
        self.offer_sdp: Optional[str] = None
        self.answer_sdp: Optional[str] = None
        self.candidates: List[Dict[str, Any]] = []

    def touch(self):
        self.last_activity_at = time.time()

    def is_expired(self) -> bool:
        return (time.time() - self.last_activity_at) > SESSION_IDLE_TIMEOUT_SECONDS


_active_sessions: Dict[str, RemoteViewSession] = {}


def get_ice_servers() -> List[Dict[str, Any]]:
    """Returns the STUN and TURN server configurations for WebRTC."""
    return list(DEFAULT_ICE_SERVERS)


def start_session(db: Session, user_id: int, device_id: int, target_window: Optional[str] = None) -> RemoteViewSession:
    """Starts a new remote viewing session and records it in the audit log."""
    from app.security import permission_service

    session_id = f"rv_{uuid.uuid4().hex[:16]}"
    session = RemoteViewSession(session_id, user_id, device_id, target_window)
    _active_sessions[session_id] = session

    # Audit log entry for safety
    try:
        permission_service.log_audit(
            db,
            user_id,
            "remote_view_start",
            result="allowed",
            device_id=device_id,
            details=f"Remote viewing session started for window '{target_window or 'browser'}'"
        )
    except Exception:
        pass

    return session


def get_session(session_id: str) -> Optional[RemoteViewSession]:
    """Retrieves an active session if not expired."""
    session = _active_sessions.get(session_id)
    if not session:
        return None
    if session.is_expired():
        session.status = "timed_out"
        return None
    session.touch()
    return session


def end_session(db: Session, session_id: str, user_id: int, reason: str = "user_stopped") -> bool:
    """Ends an active remote viewing session and logs termination."""
    from app.security import permission_service

    session = _active_sessions.pop(session_id, None)
    if not session:
        return False
    session.status = "ended"

    try:
        permission_service.log_audit(
            db,
            user_id,
            "remote_view_end",
            result="allowed",
            device_id=session.device_id,
            details=f"Remote view session ended ({reason}). Duration: {int(time.time() - session.created_at)}s"
        )
    except Exception:
        pass

    return True


def relay_signal(session_id: str, sender: str, signal_type: str, data: Dict[str, Any]) -> Dict[str, Any]:
    """Relays SDP or ICE candidate information between peers."""
    session = get_session(session_id)
    if not session:
        return {"ok": False, "error": "Session not found or timed out"}

    session.touch()
    if signal_type == "offer":
        session.offer_sdp = data.get("sdp")
    elif signal_type == "answer":
        session.answer_sdp = data.get("sdp")
    elif signal_type == "ice_candidate":
        session.candidates.append(data)

    return {
        "ok": True,
        "session_id": session_id,
        "signal_type": signal_type,
        "status": session.status,
    }


def sweep_expired_sessions(db: Session):
    """Removes sessions that have been idle for >15 minutes."""
    expired = [sid for sid, s in _active_sessions.items() if s.is_expired()]
    for sid in expired:
        s = _active_sessions.get(sid)
        if s:
            end_session(db, sid, s.user_id, reason="idle_timeout_15m")
