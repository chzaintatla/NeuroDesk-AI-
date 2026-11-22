"""
Client-side half of the Service <-> Session Worker split: the Agent Service
runs as a Windows Service in Session 0 and cannot touch the screen/keyboard/
mouse itself, so any GUI-dependent step is forwarded here to the Session
Worker (agent/session/session_worker.py) over localhost HTTP.
"""
import requests

from agent.remote.control_lock import control

_SESSION_WORKER_URL = "http://127.0.0.1:8003"
_TIMEOUT = 10


def is_available() -> bool:
    try:
        res = requests.get(f"{_SESSION_WORKER_URL}/status", timeout=3)
        return res.status_code == 200 and res.json().get("interactive", False)
    except Exception:
        return False


def _unavailable_result() -> dict:
    return {
        "status": "error",
        "error": (
            "No interactive user session is available for GUI automation. "
            "The Session Worker isn't running or the workstation is locked — "
            "this step requires someone to be logged in (see Privacy Mode)."
        ),
    }


def keyboard(text: str = None, keys: list = None) -> dict:
    control.checkpoint()  # outside the try: a Stop must not look like a worker error
    try:
        with control.input:
            res = requests.post(
                f"{_SESSION_WORKER_URL}/gui/keyboard",
                json={"text": text, "keys": keys},
                timeout=_TIMEOUT,
            )
        if res.status_code == 200:
            return res.json()
        return {"status": "error", "error": res.text}
    except requests.exceptions.ConnectionError:
        return _unavailable_result()
    except Exception as e:
        return {"status": "error", "error": str(e)}


def mouse(action: str = "move", x: int = None, y: int = None) -> dict:
    control.checkpoint()
    try:
        with control.input:
            res = requests.post(
                f"{_SESSION_WORKER_URL}/gui/mouse",
                json={"action": action, "x": x, "y": y},
                timeout=_TIMEOUT,
            )
        if res.status_code == 200:
            return res.json()
        return {"status": "error", "error": res.text}
    except requests.exceptions.ConnectionError:
        return _unavailable_result()
    except Exception as e:
        return {"status": "error", "error": str(e)}


def screenshot() -> dict:
    try:
        res = requests.post(f"{_SESSION_WORKER_URL}/gui/screenshot", timeout=_TIMEOUT)
        if res.status_code == 200:
            return res.json()
        return {"status": "error", "error": res.text}
    except requests.exceptions.ConnectionError:
        return _unavailable_result()
    except Exception as e:
        return {"status": "error", "error": str(e)}
