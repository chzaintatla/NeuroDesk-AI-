"""Pictures of one monitor, as video frames.

On a single-monitor Windows PC this uses Desktop Duplication (FFmpeg's ddagrab, inside PyAV): a few ms of CPU a frame, cursor
included. Otherwise, and whenever that fails (rotated or HDR screen, RDP session), the OS adapter grabs the screen. Desktop
Duplication numbers its outputs differently from the monitor list, so it is not used with several monitors.

An instance belongs to one thread: create, use and close it there."""
import logging
import math
import os
import time
from typing import Optional, Tuple

from agent.remote.platform_adapter import Monitor, PlatformAdapter, RemoteError

try:
    import av
    import av.filter
    AVAILABLE = True
except ImportError:
    av = None
    AVAILABLE = False

log = logging.getLogger("neurodesk.remote.capture")

MAX_AREA = 1280 * 720  # what H.264 level 3.1 allows; every phone's decoder handles it
RETRY_FAST_AFTER = 10.0


def fit(width: int, height: int, max_width: int) -> Tuple[int, int]:
    """The streamed size: same shape, not enlarged, within max_width and MAX_AREA, with even sides."""
    scale = min(1.0, max_width / width, math.sqrt(MAX_AREA / (width * height)))
    w, h = round(width * scale), round(height * scale)
    return max(2, w - w % 2), max(2, h - h % 2)


class ScreenCapture:
    def __init__(self, adapter: PlatformAdapter):
        self.adapter = adapter
        self.backend = "none"
        self._graph = self._sink = None
        self._monitor: Optional[Monitor] = None
        self._fast_allowed = False
        self._retry_at = 0.0

    def select(self, monitor: Monitor, monitor_count: int) -> None:
        if monitor == self._monitor:
            return
        self.close()
        self._monitor = monitor
        self._fast_allowed = os.name == "nt" and AVAILABLE and monitor_count == 1 and "ddagrab" in av.filter.filters_available
        self._retry_at = 0.0

    def _open_fast(self) -> None:
        g = av.filter.Graph()
        src = g.add("ddagrab", output_idx="0", framerate="60", draw_mouse="1")
        download, fmt, sink = g.add("hwdownload"), g.add("format", "bgra"), g.add("buffersink")
        src.link_to(download)
        download.link_to(fmt)
        fmt.link_to(sink)
        g.configure()
        self._graph, self._sink = g, sink

    def frame(self) -> "av.VideoFrame":
        if self._monitor is None:
            raise RemoteError("no_monitor", "No screen is selected.")
        if self._fast_allowed and time.monotonic() >= self._retry_at:
            try:
                if self._sink is None:
                    self._open_fast()
                frame = self._sink.pull()
                if (frame.width, frame.height) == (self._monitor.width, self._monitor.height):
                    self.backend = "desktop_duplication"
                    return frame
                raise ValueError(f"the output is {frame.width}x{frame.height}")
            except Exception as exc:  # also after UAC or a resolution change, which end a duplication
                log.info("Desktop Duplication is not usable now (%s); grabbing the screen instead", exc)
                self.close()
                self._retry_at = time.monotonic() + RETRY_FAST_AFTER
        data, w, h = self.adapter.grab(self._monitor)
        frame = av.VideoFrame(w, h, "bgra")
        plane = frame.planes[0]
        row = w * 4
        if plane.line_size != row:  # FFmpeg pads the rows
            pad = bytes(plane.line_size - row)
            data = b"".join(data[i:i + row] + pad for i in range(0, len(data), row))
        plane.update(data)
        self.backend = "screen_grab"
        return frame

    def close(self) -> None:
        self._graph = self._sink = None  # Windows allows one duplication per output, so let go before opening another
