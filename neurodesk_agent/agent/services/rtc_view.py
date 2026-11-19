"""A direct video connection (WebRTC) for the remote view, as an upgrade to the picture relay (Phase 12, leftover).

The phone makes the offer (it wants to receive one video and opens an "input" data channel); this PC answers with a video track that
shows the one browser window of the open remote-view session, and replays what arrives on the data channel as the same checked
input the relay uses (remote_view.inject_input). The pictures travel straight to the phone (STUN) or through a TURN server when the
server has one; nothing about the window passes through NeuroDesk's server. When no direct path can be made the phone and the desktop
app keep using the relay, so this never replaces it, it only makes it faster.

Safety rules, on top of remote_view's:
  * an offer is answered only while a remote-view session with that id is open here, and not during Emergency Stop;
  * the track draws only that session's window, and ends as soon as the session ends;
  * the data channel accepts only the input the relay accepts (same actions, ranges and key list), one event at a time."""
import asyncio
import fractions
import json
import time
from typing import Any, Dict, List, Optional

from agent.services import remote_view, stop_control

try:
    import av
    from aiortc import MediaStreamTrack, RTCConfiguration, RTCIceServer, RTCPeerConnection, RTCSessionDescription
    from aiortc.sdp import candidate_from_sdp
    AVAILABLE = True
except ImportError:  # the agent still runs; remote view then uses the picture relay only
    AVAILABLE = False
    MediaStreamTrack = object

FPS = 15
MIN_WIDTH, MAX_WIDTH = 320, 1280
ALLOWED_ACTIONS = {"tap", "double_tap", "right_click", "long_press", "scroll", "text", "key"}

settings: Dict[str, Any] = {"max_width": 720}
_peers: Dict[str, "Peer"] = {}


def clean_input(event: Any) -> Optional[dict]:
    """One input event from the data channel, or None when it is not something the relay would accept."""
    if not isinstance(event, dict) or event.get("action") not in ALLOWED_ACTIONS:
        return None
    out: Dict[str, Any] = {"action": event["action"]}
    try:
        if out["action"] in ("tap", "double_tap", "right_click", "long_press", "scroll"):
            x, y = float(event.get("x", 0.5)), float(event.get("y", 0.5))
            if not (0.0 <= x <= 1.0 and 0.0 <= y <= 1.0):
                return None
            out.update(x=x, y=y)
            if out["action"] == "scroll":
                out["delta"] = max(-1200, min(1200, int(event.get("delta", -120))))
        elif out["action"] == "text":
            text = event.get("text")
            if not isinstance(text, str) or not text or len(text) > 500:
                return None
            out["text"] = text
        else:
            out["key"] = str(event.get("key") or "").lower()
    except (TypeError, ValueError):
        return None
    return out


class WindowTrack(MediaStreamTrack):
    """Video of the session's browser window, FPS pictures a second, as large as `settings["max_width"]` allows."""
    kind = "video"

    def __init__(self, session_id: str):
        super().__init__()
        self.session_id = session_id
        self._started = time.monotonic()
        self._next = self._started
        self._last = None
        self.frames = 0

    def _picture(self):
        """The window as a PIL image (even sides, as video needs), or the previous picture when it cannot be captured this time."""
        from PIL import Image
        with remote_view._lock:
            ok = remote_view._state.active and remote_view._state.session_id == self.session_id and not stop_control.is_stopped()
            hwnd = remote_view._state.hwnd
            if ok:
                remote_view._state.touch()  # someone is watching: the session is in use
        if not ok:
            return None
        if remote_view.u32.IsIconic(hwnd):
            remote_view.u32.ShowWindow(hwnd, remote_view.SW_SHOWNOACTIVATE)
        grabbed = remote_view._grab(hwnd)
        if not grabbed:
            return self._last
        data, w, h = grabbed
        img = Image.frombuffer("RGBA", (w, h), data, "raw", "BGRA", 0, 1).convert("RGB")
        width = max(MIN_WIDTH, min(MAX_WIDTH, int(settings.get("max_width", 720)))) if w > MIN_WIDTH else w
        width = min(width, w)
        height = max(2, round(h * width / w))
        img = img.resize((width - width % 2 or 2, height - height % 2 or 2), Image.BILINEAR)
        self._last = img
        return img

    async def recv(self):
        wait = self._next - time.monotonic()
        if wait > 0:
            await asyncio.sleep(wait)
        self._next = max(time.monotonic(), self._next) + 1.0 / FPS
        img = await asyncio.get_running_loop().run_in_executor(None, self._picture)
        if img is None:  # the session ended: the picture stops, the peer is closed
            asyncio.ensure_future(close_session(self.session_id))
            from PIL import Image
            img = Image.new("RGB", (320, 180), (0, 0, 0))
        frame = av.VideoFrame.from_image(img)
        frame.pts = int((time.monotonic() - self._started) * 90000)
        frame.time_base = fractions.Fraction(1, 90000)
        self.frames += 1
        return frame


class Peer:
    def __init__(self, session_id: str, pc: "RTCPeerConnection", track: WindowTrack):
        self.session_id, self.pc, self.track = session_id, pc, track
        self.connected = False
        self.channel_open = False
        self.inputs = 0


def is_connected(session_id: Optional[str]) -> bool:
    p = _peers.get(session_id or "")
    return bool(p and p.connected and remote_view._state.active and remote_view._state.session_id == session_id)


def peer_info(session_id: Optional[str]) -> Dict[str, Any]:
    p = _peers.get(session_id or "")
    return {"rtc_available": AVAILABLE, "rtc_connected": is_connected(session_id), "rtc_frames": p.track.frames if p else 0, "rtc_inputs": p.inputs if p else 0}


def _servers(ice_servers: List[dict]) -> list:
    out = []
    for s in ice_servers or []:
        urls = s.get("urls")
        if urls:
            out.append(RTCIceServer(urls=urls, username=s.get("username"), credential=s.get("credential")))
    return out


async def accept_offer(session_id: str, sdp: str, ice_servers: Optional[List[dict]] = None) -> Dict[str, Any]:
    """The answer to the phone's offer, or {"ok": False, code, error}."""
    if not AVAILABLE:
        return {"ok": False, "code": "unsupported", "error": "Direct video is not installed on this PC; the picture relay is used."}
    if stop_control.is_stopped():
        return {"ok": False, "code": "stopped", "error": "Emergency Stop is on."}
    with remote_view._lock:
        if not remote_view._state.active or remote_view._state.session_id != session_id:
            return {"ok": False, "code": "no_session", "error": "That remote view is not open on this PC."}
    if not isinstance(sdp, str) or not sdp.strip() or len(sdp) > 20000:
        return {"ok": False, "code": "bad_args", "error": "The offer is missing or too large."}
    await close_session(session_id)  # a new offer replaces an earlier connection of the same session
    pc = RTCPeerConnection(RTCConfiguration(iceServers=_servers(ice_servers or [])))
    track = WindowTrack(session_id)
    peer = Peer(session_id, pc, track)
    _peers[session_id] = peer

    @pc.on("datachannel")
    def on_channel(channel):
        if channel.label != "input":
            return
        peer.channel_open = True

        @channel.on("message")
        def on_message(message):
            if not isinstance(message, str) or len(message) > 2000 or not is_connected_or_pending(session_id):
                return
            try:
                event = clean_input(json.loads(message))
            except ValueError:
                return
            if event is None:
                return
            peer.inputs += 1
            asyncio.get_running_loop().run_in_executor(None, lambda: remote_view.inject_input(
                None, event["action"], event.get("x", 0.5), event.get("y", 0.5), event.get("text", ""), event.get("delta", 0), event.get("key", "")))

    @pc.on("connectionstatechange")
    async def on_state():
        peer.connected = pc.connectionState == "connected"
        if pc.connectionState in ("failed", "closed"):
            await close_session(session_id)

    try:
        await pc.setRemoteDescription(RTCSessionDescription(sdp=sdp, type="offer"))
        pc.addTrack(track)
        await pc.setLocalDescription(await pc.createAnswer())
    except Exception as exc:  # a malformed offer, or no video in it
        await close_session(session_id)
        return {"ok": False, "code": "bad_offer", "error": f"The offer could not be answered: {type(exc).__name__}"}
    return {"ok": True, "sdp": pc.localDescription.sdp, "type": "answer"}


def is_connected_or_pending(session_id: str) -> bool:
    """Input is taken while the session is open here (the data channel may open a moment before the video is reported connected)."""
    return remote_view._state.active and remote_view._state.session_id == session_id and not stop_control.is_stopped()


async def add_candidate(session_id: str, candidate: str, sdp_mid: Optional[str] = None, sdp_mline_index: Optional[int] = None) -> Dict[str, Any]:
    peer = _peers.get(session_id)
    if peer is None:
        return {"ok": False, "code": "no_peer", "error": "There is no direct connection for that remote view."}
    if not candidate:  # an empty candidate means "no more"
        return {"ok": True}
    try:
        c = candidate_from_sdp(candidate.split(":", 1)[1] if candidate.startswith("candidate:") else candidate)
        c.sdpMid, c.sdpMLineIndex = sdp_mid, sdp_mline_index
        await peer.pc.addIceCandidate(c)
    except Exception as exc:
        return {"ok": False, "code": "bad_candidate", "error": f"{type(exc).__name__}"}
    return {"ok": True}


def set_quality(max_width: int) -> Dict[str, Any]:
    settings["max_width"] = max(MIN_WIDTH, min(MAX_WIDTH, int(max_width)))
    return {"ok": True, "max_width": settings["max_width"]}


async def close_session(session_id: str) -> None:
    peer = _peers.pop(session_id, None)
    if peer is not None:
        peer.connected = False
        try:
            peer.track.stop()
            await peer.pc.close()
        except Exception:
            pass


async def close_all() -> None:
    for sid in list(_peers):
        await close_session(sid)
