"""Requests, responses and socket events of the remote desktop.

The PC's agent checks every event again (agent/remote/security.py): input can reach it on the encrypted data channel, which
this server never sees."""

from typing import Any, Dict, List, Literal, Optional, Union

from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictInt, ValidationError, model_validator

# ---------------------------------------------------------------- REST


class ConnectRequest(BaseModel):
    device_id: int
    # a random secret the phone made for itself: lets a PC that trusts this phone start without asking. Never logged.
    phone_id: Optional[str] = Field(None, pattern=r"^[A-Za-z0-9_-]{20,100}$")


class AttachRequest(BaseModel):
    session_id: str = Field(max_length=80)


class DisconnectRequest(BaseModel):
    session_id: str = Field(max_length=80)
    reason: Optional[str] = Field(None, max_length=200)  # shown on the other side


class OfferRequest(BaseModel):
    session_id: str = Field(max_length=80)
    sdp: str = Field(min_length=1, max_length=32000)
    offer_id: Optional[str] = Field(None, max_length=40)


class AnswerRequest(OfferRequest):
    pass


class DeviceInfo(BaseModel):
    id: int
    name: str
    os: str


class ConnectResponse(BaseModel):
    session_id: str
    session_token: str
    ws_path: str
    code: str
    expires_at: str
    device: DeviceInfo
    ice_servers: List[Dict[str, Any]]


class AttachResponse(BaseModel):
    session_id: str
    session_token: str
    code: str
    requester: str
    expires_in: int
    phone_id: str = ""
    auto_approve: bool = False


class TaskActivity(BaseModel):
    id: int
    title: str
    status: str
    action: str = ""
    step: Optional[int] = None
    total: Optional[int] = None
    error: Optional[str] = None
    conversation_id: Optional[int] = None


class StatusResponse(BaseModel):
    device: DeviceInfo
    online: bool
    paired: bool
    session: Optional[Dict[str, Any]] = None
    tasks: List[TaskActivity]


class OkResponse(BaseModel):
    ok: bool = True


# ---------------------------------------------------------------- socket events from the phone


class _Event(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)


Number = Union[StrictInt, float]


class Point(_Event):
    x: Optional[Number] = Field(None, ge=0, le=1)
    y: Optional[Number] = Field(None, ge=0, le=1)

    @model_validator(mode="after")
    def together(self):
        if (self.x is None) != (self.y is None):
            raise ValueError("x and y go together")
        return self


Button = Literal["left", "right", "middle"]


class Move(Point):
    dx: Optional[Number] = Field(None, ge=-1, le=1)
    dy: Optional[Number] = Field(None, ge=-1, le=1)

    @model_validator(mode="after")
    def somewhere(self):
        if self.x is None and self.dx is None and self.dy is None:
            raise ValueError("say where to")
        return self


class Click(Point):
    button: Optional[Button] = None


class DoubleClick(Point):
    after_click: Optional[StrictBool] = None


class Drag(_Event):
    x: Number = Field(ge=0, le=1)
    y: Number = Field(ge=0, le=1)
    to_x: Number = Field(ge=0, le=1)
    to_y: Number = Field(ge=0, le=1)
    button: Optional[Button] = None


class Scroll(Point):
    dx: Optional[StrictInt] = Field(None, ge=-2400, le=2400)
    dy: Optional[StrictInt] = Field(None, ge=-2400, le=2400)


class Text(_Event):
    text: str = Field(min_length=1, max_length=2000)


class Key(_Event):
    key: str = Field(min_length=1, max_length=20)


class Keys(_Event):
    keys: List[str] = Field(min_length=1, max_length=6)

    @model_validator(mode="after")
    def short(self):
        if any(not 1 <= len(k) <= 20 for k in self.keys):
            raise ValueError("not a key")
        return self


class WindowId(_Event):
    window_id: StrictInt = Field(gt=0, lt=2**63)


class WindowAction(WindowId):
    action: Literal["focus", "minimize", "maximize", "restore", "close", "resize", "move"]
    width: Optional[Number] = Field(None, ge=0.2, le=1)
    height: Optional[Number] = Field(None, ge=0.2, le=1)
    monitor: Optional[StrictInt] = Field(None, ge=0, le=15)

    @model_validator(mode="after")
    def complete(self):
        if self.action == "resize" and (self.width is None or self.height is None):
            raise ValueError("resize needs a width and a height")
        if self.action == "move" and self.monitor is None:
            raise ValueError("move needs a monitor")
        return self


class AppOpen(_Event):
    app_id: Optional[str] = Field(None, min_length=1, max_length=300)
    name: Optional[str] = Field(None, min_length=1, max_length=120)

    @model_validator(mode="after")
    def named(self):
        if not self.app_id and not self.name:
            raise ValueError("say which app")
        return self


class AppClose(_Event):
    window_id: Optional[StrictInt] = Field(None, gt=0, lt=2**63)
    name: Optional[str] = Field(None, min_length=1, max_length=120)

    @model_validator(mode="after")
    def named(self):
        if not self.window_id and not self.name:
            raise ValueError("say which app")
        return self


class Browser(_Event):
    action: Literal[
        "navigate",
        "search",
        "back",
        "forward",
        "refresh",
        "new_tab",
        "close_tab",
        "reopen_tab",
        "next_tab",
        "previous_tab",
        "new_window",
        "address_bar",
        "find",
        "downloads",
    ]
    value: Optional[str] = Field(None, max_length=2000)


class Monitor(_Event):
    index: StrictInt = Field(ge=0, le=15)


class Quality(_Event):
    quality: Literal["auto", "low", "balanced", "high"]


class Mode(_Event):
    mode: Literal["manual", "ai", "collaborative"]


class Confirm(_Event):
    confirmation_id: str = Field(min_length=1, max_length=64)
    approve: StrictBool


class ConnectionState(_Event):
    foreground: Optional[StrictBool] = None


class Ping(_Event):
    t: Optional[Number] = Field(None, ge=0, le=2**53)


class Nothing(_Event):
    pass


class Screenshot(_Event):
    width: Optional[StrictInt] = Field(None, ge=240, le=2560)  # a smaller picture for a slow network
    quality: Optional[StrictInt] = Field(None, ge=20, le=90)
    frame: Optional[StrictBool] = None  # one picture of the low-bandwidth view


class Offer(_Event):
    sdp: str = Field(min_length=1, max_length=32000)
    offer_id: Optional[str] = Field(None, max_length=40)


class Candidate(_Event):
    candidate: str = Field(max_length=1000)
    sdpMid: Optional[str] = Field(None, max_length=32)
    sdpMLineIndex: Optional[StrictInt] = Field(None, ge=0, le=16)


EVENTS = {
    "mouse_move": Move,
    "mouse_click": Click,
    "mouse_double_click": DoubleClick,
    "mouse_right_click": Point,
    "mouse_down": Click,
    "mouse_up": Click,
    "mouse_drag": Drag,
    "mouse_scroll": Scroll,
    "keyboard_type": Text,
    "keyboard_press": Key,
    "keyboard_shortcut": Keys,
    "key_down": Key,
    "key_up": Key,
    "window_list": Nothing,
    "window_switch": WindowId,
    "window_action": WindowAction,
    "app_list": Nothing,
    "app_open": AppOpen,
    "app_close": AppClose,
    "browser_action": Browser,
    "monitor_select": Monitor,
    "quality_change": Quality,
    "screenshot_request": Screenshot,
    "control_mode_change": Mode,
    "agent_pause": Nothing,
    "agent_resume": Nothing,
    "agent_stop": Nothing,
    "confirm_action": Confirm,
    "connection_status": ConnectionState,
    "ping": Ping,
    "offer": Offer,
    "candidate": Candidate,
    "session_end": Nothing,
}


def clean_event(message) -> Optional[dict]:
    """The event with only its known fields, or None when it is not a valid one."""
    if not isinstance(message, dict) or not isinstance(message.get("type"), str) or message["type"] not in EVENTS:
        return None
    data = message.get("data")
    if data is None:
        data = {}
    try:
        checked = EVENTS[message["type"]].model_validate(data)
    except ValidationError:
        return None
    out = {"type": message["type"], "data": checked.model_dump(exclude_none=True)}
    rid = message.get("id")
    if isinstance(rid, str) and len(rid) <= 40:
        out["id"] = rid
    return out
