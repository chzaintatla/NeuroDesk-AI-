"""WebRTC video of the desktop, plus the "control" data channel for low-latency input.

H.264 is preferred (VP8 if the phone has none). Two things adapt to the network: the bitrate, from the phone's receiver estimate
(handled by aiortc), and size / frame rate, from packet loss and round-trip time (QualityLadder). A still screen drops to a
few frames a second and is not converted again. Media is always DTLS-SRTP."""
import asyncio
import concurrent.futures
import fractions
import logging
import time
from typing import Callable, List, Optional

from agent.remote.platform_adapter import PlatformAdapter, RemoteError
from agent.remote.screen_capture import ScreenCapture, fit

try:
    import av
    from aiortc import MediaStreamTrack, RTCConfiguration, RTCIceServer, RTCPeerConnection, RTCRtpSender, RTCSessionDescription
    from aiortc.codecs.h264 import MAX_FRAME_RATE, H264Encoder
    from aiortc.mediastreams import MediaStreamError
    from aiortc.sdp import candidate_from_sdp
    AVAILABLE = True
except ImportError:
    AVAILABLE = False
    MediaStreamTrack = H264Encoder = object

log = logging.getLogger("neurodesk.remote.video")

LEVELS = [(640, 10), (854, 15), (960, 20), (1280, 20), (1280, 25)]  # (width, frames a second)
PRESETS = {"low": (640, 12), "balanced": (960, 20), "high": (1280, 25)}
STILL_FPS, STILL_AFTER = 4, 1.0


class QualityLadder:
    """Automatic quality: down at once on a bad network, up one step after the network has been good for a while."""

    GOOD_SAMPLES_TO_RISE = 4

    def __init__(self):
        self.level = 3
        self.mode = "auto"
        self.network = "unknown"
        self._good = 0

    def set_mode(self, mode: str) -> None:
        if mode != "auto" and mode not in PRESETS:
            raise RemoteError("bad_quality", "Quality is auto, low, balanced or high.")
        self.mode = mode

    @property
    def target(self):
        return LEVELS[self.level] if self.mode == "auto" else PRESETS[self.mode]

    def sample(self, loss: Optional[float], rtt_ms: Optional[float]) -> str:
        """loss is 0..1 of the packets since the last sample."""
        if loss is None and rtt_ms is None:
            return self.network
        loss, rtt_ms = loss or 0.0, rtt_ms or 0.0
        if loss > 0.08 or rtt_ms > 600:
            self.network, self._good = "poor", 0
            self.level = max(0, self.level - 1)
        elif loss > 0.03 or rtt_ms > 250:
            self.network, self._good = "fair", 0
        else:
            self.network = "good"
            self._good += 1
            if self._good >= self.GOOD_SAMPLES_TO_RISE:
                self._good = 0
                self.level = min(len(LEVELS) - 1, self.level + 1)
        return self.network


class FastH264Encoder(H264Encoder):
    """aiortc's encoder with x264's "veryfast" preset: about a quarter of the CPU of the default at the same bitrate."""

    def _encode_frame(self, frame, force_keyframe):
        c = self.codec
        if (c is None or (frame.width, frame.height) != (c.width, c.height)
                or abs(self.target_bitrate - c.bit_rate) / c.bit_rate > 0.1):
            self.buffer_data, self.buffer_pts = b"", None
            c = av.CodecContext.create("libx264", "w")
            c.width, c.height, c.bit_rate, c.pix_fmt = frame.width, frame.height, self.target_bitrate, "yuv420p"
            c.framerate, c.time_base = fractions.Fraction(MAX_FRAME_RATE, 1), fractions.Fraction(1, MAX_FRAME_RATE)
            c.options = {"level": "31", "tune": "zerolatency", "preset": "veryfast"}
            c.profile = "Baseline"
            self.codec = c
        yield from super()._encode_frame(frame, force_keyframe)


class DesktopTrack(MediaStreamTrack):
    kind = "video"

    def __init__(self, adapter: PlatformAdapter, monitor: Callable, ladder: QualityLadder, allowed: Callable[[], bool]):
        super().__init__()
        self._adapter, self._monitor, self._ladder, self._allowed = adapter, monitor, ladder, allowed
        # one thread for the life of the track: capture state is tied to a thread
        self._thread = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="remote-capture")
        self._capture = ScreenCapture(adapter)
        self._began = self._next = self._changed = time.monotonic()
        self._raw = self._last = None
        self._black = False
        self.frames = 0
        self.fps = 0.0
        self.size = (0, 0)
        self._window = (self._began, 0)

    @property
    def backend(self) -> str:
        return self._capture.backend

    def wake(self) -> None:
        """Input arrived: back to the full frame rate."""
        self._changed = time.monotonic()
        self._next = min(self._next, self._changed + 1 / self._ladder.target[1])

    def _produce(self):
        width = self._ladder.target[0]
        try:
            monitor, count = self._monitor()
            self._capture.select(monitor, count)
            src = self._capture.frame()
        except RemoteError as exc:
            if not self._black:
                log.info("no picture: %s", exc.message)
                w, h = self.size if self.size[0] else (640, 360)
                blank = av.VideoFrame(w, h, "yuv420p")
                for plane, value in zip(blank.planes, (16, 128, 128)):
                    plane.update(bytes([value]) * plane.buffer_size)
                self._last, self._raw, self._black, self.size = blank, None, True, (w, h)
            return self._last
        size = fit(src.width, src.height, width)
        raw = bytes(src.planes[0])
        if self._black or self._last is None or size != self.size or raw != self._raw:
            self._last = src.reformat(*size, "yuv420p", interpolation="BILINEAR")
            self._raw, self._black, self.size = raw, False, size
            self._changed = time.monotonic()
        return self._last

    async def recv(self):
        delay = self._next - time.monotonic()
        while delay > 0:  # wake() can shorten the wait
            await asyncio.sleep(min(delay, 0.04))
            delay = self._next - time.monotonic()
        if self.readyState != "live" or not self._allowed():
            self.stop()
            raise MediaStreamError
        began = time.monotonic()
        try:
            src = await asyncio.get_running_loop().run_in_executor(self._thread, self._produce)
        except RuntimeError:  # stopped meanwhile
            raise MediaStreamError
        fps = self._ladder.target[1]
        if began - self._changed > STILL_AFTER:
            fps = min(fps, STILL_FPS)
        self._next = began + 1 / fps
        frame = av.VideoFrame(src.width, src.height, "yuv420p")  # a new object each time: the encoder writes pts and picture type into it
        for dst, plane in zip(frame.planes, src.planes):
            dst.update(plane)
        frame.pts = int((time.monotonic() - self._began) * 90000)
        frame.time_base = fractions.Fraction(1, 90000)
        self.frames += 1
        since, count = self._window
        if began - since >= 1:
            self.fps = (self.frames - count) / (began - since)
            self._window = (began, self.frames)
        return frame

    def stop(self):
        if self.readyState == "live":
            super().stop()
            try:
                self._thread.submit(self._capture.close)
            except RuntimeError:
                pass
            self._thread.shutdown(wait=False)


def ice_servers(raw: Optional[List[dict]]) -> list:
    out = []
    for s in raw if isinstance(raw, list) else []:
        urls = s.get("urls") if isinstance(s, dict) else None
        urls = [urls] if isinstance(urls, str) else urls
        if not isinstance(urls, list):
            continue
        urls = [u for u in urls if isinstance(u, str) and u.startswith(("stun:", "turn:", "turns:"))]
        if urls:
            out.append(RTCIceServer(urls=urls, username=s.get("username"), credential=s.get("credential")))
    return out


class VideoStreamer:
    def __init__(self, adapter: PlatformAdapter, monitor: Callable, allowed: Callable[[], bool], on_message: Callable[[str], None]):
        self._adapter, self._monitor, self._allowed, self._on_message = adapter, monitor, allowed, on_message
        self.ladder = QualityLadder()
        self.track: Optional[DesktopTrack] = None
        self.codec = ""
        self.rtt_ms: Optional[float] = None
        self._pc = self._sender = self._channel = None
        self._seen = (0, 0)  # packets sent, packets lost at the last sample

    @property
    def connected(self) -> bool:
        return bool(self._pc and self._pc.connectionState == "connected")

    async def answer(self, sdp: str, servers: Optional[List[dict]] = None) -> str:
        if not AVAILABLE:
            raise RemoteError("unsupported", "Video streaming (aiortc) is not installed with the agent.")
        if not self._allowed():
            raise RemoteError("not_active", "Remote access has not been approved on the PC.")
        await self.close()
        pc = RTCPeerConnection(RTCConfiguration(iceServers=ice_servers(servers)))
        track = DesktopTrack(self._adapter, self._monitor, self.ladder, self._allowed)
        self._pc, self.track = pc, track

        @pc.on("datachannel")
        def on_channel(channel):
            if channel.label != "control":
                return
            self._channel = channel

            @channel.on("message")
            def on_message(message):
                if self._channel is channel and isinstance(message, str):
                    self._on_message(message)

        try:
            await pc.setRemoteDescription(RTCSessionDescription(sdp=sdp, type="offer"))
            video = next((t for t in pc.getTransceivers() if t.kind == "video"), None)
            if video is None:
                raise ValueError("no video in the offer")
            self._sender = pc.addTrack(track)
            codecs = RTCRtpSender.getCapabilities("video").codecs
            video.setCodecPreferences(sorted(codecs, key=lambda c: {"video/h264": 0, "video/rtx": 2}.get(c.mimeType.lower(), 1)))
            await pc.setLocalDescription(await pc.createAnswer())
            chosen = getattr(video, "_codecs", None) or []
            self.codec = chosen[0].mimeType if chosen else ""
            if self.codec.lower() == "video/h264" and hasattr(self._sender, "_RTCRtpSender__encoder"):
                self._sender._RTCRtpSender__encoder = FastH264Encoder()  # aiortc makes one only when none is set
        except Exception as exc:
            log.warning("offer refused: %s: %s", type(exc).__name__, exc)
            await self.close()
            raise RemoteError("bad_offer", "The video connection could not be set up.")
        return pc.localDescription.sdp

    async def add_candidate(self, candidate: str, mid: Optional[str], line: Optional[int]) -> None:
        if not self._pc or not candidate:
            return
        try:
            c = candidate_from_sdp(candidate.split(":", 1)[1] if candidate.startswith("candidate:") else candidate)
            c.sdpMid, c.sdpMLineIndex = mid, line
            await self._pc.addIceCandidate(c)
        except Exception as exc:  # one bad candidate is not a failed connection
            log.info("candidate ignored: %s", exc)

    def send(self, message: str) -> bool:
        channel = self._channel
        if not channel or channel.readyState != "open" or channel.bufferedAmount > 256 * 1024:
            return False
        try:
            channel.send(message)
            return True
        except Exception:
            return False

    async def sample_network(self) -> str:
        if not self._sender or not self.connected:
            return self.ladder.network
        sent = lost = rtt = None
        for s in (await self._sender.getStats()).values():
            if s.type == "outbound-rtp":
                sent = s.packetsSent
            elif s.type == "remote-inbound-rtp":
                lost = s.packetsLost
                rtt = getattr(s, "roundTripTime", None)
        if rtt:
            self.rtt_ms = rtt * 1000
        loss = None
        if sent is not None and lost is not None:
            before_sent, before_lost = self._seen
            if sent - before_sent >= 10:
                loss = min(1.0, max(0, lost - before_lost) / (sent - before_sent))
                self._seen = (sent, lost)
        return self.ladder.sample(loss, self.rtt_ms)

    def stats(self) -> dict:
        t = self.track
        return {"connected": self.connected, "codec": self.codec.split("/")[-1], "quality": self.ladder.mode, "network": self.ladder.network,
                "target_fps": self.ladder.target[1], "fps": round(t.fps, 1) if t else 0,
                "width": t.size[0] if t else 0, "height": t.size[1] if t else 0, "capture": t.backend if t else "none",
                "rtt_ms": round(self.rtt_ms) if self.rtt_ms else None}

    async def close(self) -> None:
        pc, track = self._pc, self.track
        self._pc = self._sender = self._channel = self.track = None
        self._seen, self.rtt_ms = (0, 0), None
        if track:
            track.stop()
        if pc:
            try:
                await pc.close()
            except Exception:
                log.exception("closing the video connection failed")
