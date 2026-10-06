"""
NeuroDesk Session Worker — runs GUI automation (PyAutoGUI: keyboard, mouse,
screenshots) inside the logged-in user's interactive desktop session.

This is deliberately a SEPARATE process from the Agent Service. Windows runs
services in Session 0, which has no desktop and cannot interact with the
screen, keyboard, or mouse — PyAutoGUI simply doesn't work there. So GUI work
is split out into this small process, launched into the user's own session
(see agent/service/session_worker_autostart.py), and the Service talks to it
over localhost HTTP instead of calling PyAutoGUI directly.

Runs on http://127.0.0.1:8003. Intentionally not exposed beyond localhost.
"""
from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
from typing import Optional

app = FastAPI(title="NeuroDesk Session Worker", version="1.0.0")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://127.0.0.1:8002", "http://localhost:8002"],
    allow_methods=["*"],
    allow_headers=["*"],
)


def _pyautogui():
    """Import lazily: pyautogui touches the display on import in some
    environments, and this module must still be importable (for tests /
    tooling) on a machine without a desktop session."""
    import pyautogui
    pyautogui.FAILSAFE = True
    return pyautogui


@app.get("/")
def home():
    return {"message": "NeuroDesk Session Worker Running", "version": "1.0.0"}


@app.get("/status")
def status():
    try:
        pag = _pyautogui()
        size = pag.size()
        return {"status": "online", "interactive": True, "screen_size": {"width": size.width, "height": size.height}}
    except Exception as e:
        # No interactive desktop available (e.g. workstation locked) — report
        # this rather than crash, so the caller can fall back per Privacy Mode.
        return {"status": "online", "interactive": False, "error": str(e)}


class KeyboardRequest(BaseModel):
    text: Optional[str] = None
    keys: Optional[list[str]] = None  # e.g. ["ctrl", "c"] for a hotkey combo


@app.post("/gui/keyboard")
def keyboard_action(req: KeyboardRequest):
    pag = _pyautogui()
    try:
        if req.keys:
            pag.hotkey(*req.keys)
        elif req.text:
            pag.typewrite(req.text, interval=0.02)
        else:
            raise HTTPException(status_code=400, detail="Provide either 'text' or 'keys'")
        return {"status": "success"}
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


class MouseRequest(BaseModel):
    action: str = "move"  # move | click | double_click | right_click
    x: Optional[int] = None
    y: Optional[int] = None


@app.post("/gui/mouse")
def mouse_action(req: MouseRequest):
    pag = _pyautogui()
    try:
        if req.x is not None and req.y is not None:
            pag.moveTo(req.x, req.y, duration=0.1)
        if req.action == "click":
            pag.click()
        elif req.action == "double_click":
            pag.doubleClick()
        elif req.action == "right_click":
            pag.rightClick()
        elif req.action != "move":
            raise HTTPException(status_code=400, detail=f"Unknown mouse action: {req.action}")
        return {"status": "success"}
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


@app.post("/gui/screenshot")
def screenshot():
    """Returns a base64 PNG. Used for observation/verification steps, not
    surfaced to the user unattended (Privacy Mode should gate this call)."""
    import base64
    import io
    pag = _pyautogui()
    try:
        img = pag.screenshot()
        buf = io.BytesIO()
        img.save(buf, format="PNG")
        return {"status": "success", "image_base64": base64.b64encode(buf.getvalue()).decode()}
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("agent.session.session_worker:app", host="127.0.0.1", port=8003, reload=False)
