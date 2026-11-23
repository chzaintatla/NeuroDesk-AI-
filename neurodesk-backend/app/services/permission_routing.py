"""PermissionRoutingService: where an approval is SHOWN, kept separate from what must AUTHORISE the action.

  ui_route               where the user should see the request   e.g. "mobile:chat", "desktop:browser_automation"
  execution_requirement  how the action must be authorised       app_approval | explicit_confirmation
                                                                 | os_elevation | local_confirmation

Routing a request to the phone never grants Windows administrator rights: an elevated command still shows its
UAC prompt on the PC, and `os_elevation` only records that fact. The backend, not the screen, decides every
authorisation; the origin sent by the apps is routing context, not proof of anything.

Order of preference for showing a request (never "approve automatically", never "whoever connected last"):
  1. the app the task was started in (desktop or phone), on the PC's channel
  2. if that app is not connected: the request stays pending in the database (the originating device's pending
     approvals list) and a notification is recorded
  3. another of the user's own devices, only if the user switched on `permission_notify_other_devices`
"""

import json
import re
from contextvars import ContextVar
from datetime import datetime
from typing import Optional
from urllib.parse import urlsplit

from sqlalchemy.orm import Session

from app.database.models import Command, Device, PermissionRequest
from app.services import approval_validator, permission_audit, permission_events, selection_service
from app.websocket.manager import manager
from app.websocket.protocol import build_message

PLATFORMS = ("desktop", "mobile")
SURFACES = ("chat", "browser_automation", "form_automation", "file_manager", "terminal", "applications", "other_tool")
EXECUTION_REQUIREMENTS = ("app_approval", "explicit_confirmation", "os_elevation", "local_confirmation")
ROUTING_STATUSES = ("unrouted", "delivered", "displayed", "pending_center", "rerouted")
PREF_NOTIFY_OTHER = "permission_notify_other_devices"  # "on" | "off" (default off)

# the kinds of client that are "the desktop app" / "the phone" on a PC's WebSocket channel
_KINDS = {"mobile": ("mobile",), "desktop": ("desktop", "unknown")}
_ROUTE_OK = re.compile(r"^[A-Za-z0-9_./:\-]{1,80}$")
_SECRET = re.compile(r"(?i)\b(password|passwd|pwd|passcode|pin|token|secret|api[_-]?key|otp|cvv)\b(\s*[:=]?\s*)(\S+)")

_current: ContextVar[Optional[dict]] = ContextVar("neurodesk_task_origin", default=None)


# ------------------------------------------------------------------ the origin of a task


def sanitize_origin(raw: Optional[dict]) -> dict:
    """Only known values survive. Anything else is dropped, so a client cannot invent a route or surface."""
    raw = raw or {}
    platform = str(raw.get("platform") or "").lower()
    surface = str(raw.get("surface") or "").lower()
    route = str(raw.get("route") or "")
    device = raw.get("device_id")
    try:
        device = int(device) if device not in (None, "") else None
    except (TypeError, ValueError):
        device = None
    return {
        "platform": platform if platform in PLATFORMS else None,
        "surface": surface if surface in SURFACES else None,
        "route": route if _ROUTE_OK.match(route) else None,
        "device_id": device,
    }


def origin_from_headers(headers: dict) -> Optional[dict]:
    """X-ND-Platform / X-ND-Surface / X-ND-Route / X-ND-Device, sent by the apps with every request."""
    if not any(k.startswith("x-nd-") for k in headers):
        return None
    return sanitize_origin(
        {
            "platform": headers.get("x-nd-platform"),
            "surface": headers.get("x-nd-surface"),
            "route": headers.get("x-nd-route"),
            "device_id": headers.get("x-nd-device"),
        }
    )


class OriginMiddleware:
    """Makes the caller's origin available to everything that runs for this request (create_and_dispatch)."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        headers = {
            k.decode("latin-1").lower(): v.decode("latin-1")
            for k, v in scope.get("headers", [])
            if k[:5].lower() == b"x-nd-"
        }
        origin = origin_from_headers(headers)
        token = _current.set(origin) if origin else None
        try:
            await self.app(scope, receive, send)
        finally:
            if token is not None:
                _current.reset(token)


def bind_origin(origin: Optional[dict]):
    """For code that runs outside a request (tests, background jobs). Returns a token for reset_origin."""
    return _current.set(sanitize_origin(origin) if origin else None)


def reset_origin(token) -> None:
    _current.reset(token)


def _parent_origin(db: Session, command_id) -> Optional[dict]:
    try:
        parent = db.query(Command).filter(Command.id == int(command_id)).first()
        plan = json.loads(parent.execution_plan or "{}") if parent else {}
    except Exception:
        return None
    return plan.get("origin") if isinstance(plan.get("origin"), dict) else None


def resolve_origin(db: Session, user_id: int, *, source: str, conversation_id: Optional[int], plan: dict) -> dict:
    """Where this task was started. A follow-on step (screenshot, next step, resumed choice) keeps the origin of
    the task before it, whatever screen the user is on by then. Otherwise the apps' headers, else the old
    `source` field, else "unknown" (an old client): then the approval goes to whatever is connected, as before."""
    if plan.get("chained_from") is not None:
        base = sanitize_origin(_parent_origin(db, plan["chained_from"]))
    elif isinstance(plan.get("origin"), dict):
        base = sanitize_origin(plan["origin"])
    else:
        base = sanitize_origin(_current.get())
    platform = base["platform"] or (source if source in PLATFORMS else None)
    # the device the app says it is on must be one of this user's; anything else is ignored
    device_id = base["device_id"]
    if (
        device_id is not None
        and not db.query(Device.id).filter(Device.id == device_id, Device.user_id == user_id).first()
    ):
        device_id = None
    return {
        "platform": platform,
        "device_id": device_id,
        "surface": base["surface"] or ("chat" if conversation_id else "other_tool"),
        "route": base["route"],
        "conversation_id": conversation_id,
    }


# ------------------------------------------------------------------ deciding the route


def _execution_requirement(plan: dict, risk: str) -> str:
    if plan.get("op") == "elevated" or plan.get("elevated") or plan.get("run_as_admin"):
        return "os_elevation"  # the UAC prompt appears on the PC and only someone there can answer it
    if plan.get("local_confirmation"):
        return "local_confirmation"
    if risk in ("dangerous", "critical"):
        return "explicit_confirmation"
    return "app_approval"


def resolve_route(origin: dict, plan: dict, risk: str) -> dict:
    platform = origin.get("platform") or "any"
    ui = f"{platform}:{origin.get('surface') or 'other_tool'}"
    if origin.get("route"):
        ui += f":{origin['route']}"
    elif origin.get("conversation_id") and origin.get("surface") == "chat":
        ui += f":conversation/{origin['conversation_id']}"
    return {
        "ui_route": ui,
        "fallback_ui_route": f"{platform}:pending_approvals",
        "execution_requirement": _execution_requirement(plan, risk),
    }


# ------------------------------------------------------------------ what the request says (no secrets)


def _scrub(text: str) -> str:
    return _SECRET.sub(lambda m: f"{m.group(1)}{m.group(2)}••••", text or "")


def _safe_target(target: str) -> str:
    """A web address without its query string (tokens often live there); other targets are kept short."""
    target = (target or "")[:300]
    if re.match(r"^[a-z][a-z0-9+.\-]*://", target, re.I):
        p = urlsplit(target)
        return f"{p.scheme}://{p.netloc}{p.path}"[:200]
    return _scrub(target)[:200]


def summarize(command_text: str, plan: dict) -> str:
    return _scrub((command_text or "").strip())[:200] or f"{plan.get('tool', 'task')}.{plan.get('action', 'run')}"


def details_of(plan: dict, category: str) -> dict:
    return {
        k: v
        for k, v in {
            "tool": plan.get("tool"),
            "action": plan.get("action"),
            "category": category,
            "target": _safe_target(str(plan.get("target") or "")) or None,
        }.items()
        if v
    }


def prepare(db: Session, req: PermissionRequest, command: Command, plan: dict, origin: dict, verdict: dict) -> dict:
    """Fills in the routing fields of a freshly created request and records it. Returns the route."""
    route = resolve_route(origin, plan, verdict.get("risk", "sensitive"))
    req.task_id = command.id
    req.conversation_id = command.conversation_id
    req.initiating_platform = origin.get("platform")
    req.initiating_device_id = origin.get("device_id")
    req.initiating_surface = origin.get("surface")
    req.initiating_route = origin.get("route")
    req.execution_device_id = command.device_id
    req.execution_requirement = route["execution_requirement"]
    req.preferred_ui_route = route["ui_route"]
    req.fallback_ui_route = route["fallback_ui_route"]
    req.requested_action = str(plan.get("registry_tool") or f"{plan.get('tool', 'task')}.{plan.get('action', 'run')}")[
        :80
    ]
    req.request_summary = summarize(command.command, plan)
    req.request_details = json.dumps(details_of(plan, verdict.get("category", "")))
    req.task_version = 1
    req.routing_status = "unrouted"
    approval_validator.pin_action(req, plan)  # the exact action being asked about
    db.commit()
    permission_audit.record(
        db,
        req,
        "created",
        to_status=req.status,
        detail=f"{req.requested_action}; {route['execution_requirement']}; route {route['ui_route']}",
    )
    return route


# ------------------------------------------------------------------ delivering it


def request_out(req: PermissionRequest) -> dict:
    """What an app is told about a request: enough to show and answer it, nothing secret."""

    def iso(d):
        return d.isoformat() + "Z" if d else None

    try:
        details = json.loads(req.request_details) if req.request_details else {}
    except Exception:
        details = {}
    return {
        "request_id": req.id,
        "id": req.id,
        "task_id": req.task_id or req.command_id,
        "command_id": req.command_id,
        "conversation_id": req.conversation_id,
        "category": req.category,
        "risk_level": req.risk_level,
        "status": req.status,
        "requested_action": req.requested_action,
        "summary": req.request_summary,
        "details": details,
        "execution_requirement": req.execution_requirement,
        "initiating_platform": req.initiating_platform,
        "initiating_surface": req.initiating_surface,
        "initiating_route": req.initiating_route,
        "execution_device_id": req.execution_device_id,
        "ui_route": req.preferred_ui_route,
        "fallback_ui_route": req.fallback_ui_route,
        "routing_status": req.routing_status,
        "task_version": req.task_version,
        "created_at": iso(req.created_at),
        "expires_at": iso(req.expires_at),
    }


def _connected(device_id: Optional[int], platform: Optional[str]) -> list:
    if device_id is None:
        return []
    if platform in _KINDS:
        return manager._of_kind(device_id, *_KINDS[platform])
    return list(manager.active_connections.get(device_id, []))  # origin unknown (an older app): any client


async def _send(conns: list, device_id: int, message: dict) -> int:
    import json as _json

    text = _json.dumps(message)
    sent = 0
    for c in list(conns):
        try:
            await c.send_text(text)
            sent += 1
        except Exception:
            manager.disconnect(c, device_id)
    return sent


def _set_routing(
    db: Session, req: PermissionRequest, status: str, event: str, detail: str = "", device_id: Optional[int] = None
) -> None:
    previous = req.routing_status
    req.routing_status = status
    db.commit()
    permission_audit.record(db, req, event, from_status=previous, to_status=status, device_id=device_id, detail=detail)


async def deliver_request(
    db: Session, req: PermissionRequest, command: Command, plan: dict, route: dict, extra: dict
) -> str:
    """Sends the request to the app the task was started in. Returns the routing status:
    "delivered" | "pending_center" (that app is not connected: it stays pending in the database) | "rerouted"."""
    # command_text is what the apps show: the scrubbed summary. The task's script/plan is never sent for review.
    payload = {
        **{k: v for k, v in extra.items() if k not in ("execution_plan", "command_text")},
        **request_out(req),
        "command_text": req.request_summary or "this action",
    }
    message = build_message("permission.request", payload, task_id=str(command.id))
    device_id = command.device_id
    targets = _connected(device_id, req.initiating_platform)
    if targets:
        if await _send(targets, device_id, message):
            _set_routing(
                db, req, "delivered", "delivered", f"to {req.initiating_platform or 'any'} app(s) on the PC's channel"
            )
            await permission_events.publish(req, "delivered", target_platform=req.initiating_platform)
            return "delivered"

    # the app that started the task is not reachable: keep the request, never approve it
    other = "mobile" if req.initiating_platform == "desktop" else "desktop"
    allowed = selection_service.get_pref(db, req.user_id, PREF_NOTIFY_OTHER) == "on"
    if allowed and req.initiating_platform in PLATFORMS:
        elsewhere = _connected(device_id, other)
        if elsewhere and await _send(elsewhere, device_id, message):
            await _send(
                elsewhere,
                device_id,
                build_message(
                    "permission.routing_fallback",
                    {
                        "request_id": req.id,
                        "task_id": req.task_id,
                        "conversation_id": req.conversation_id,
                        "target_platform": other,
                        "original_ui_route": req.preferred_ui_route,
                    },
                    task_id=str(command.id),
                ),
            )
            _set_routing(
                db,
                req,
                "rerouted",
                "fallback_rerouted",
                f"{req.initiating_platform} not connected; sent to {other} (user allowed it)",
            )
            return "rerouted"
    _set_routing(
        db,
        req,
        "pending_center",
        "fallback_pending_center",
        f"{req.initiating_platform or 'any'} app not connected; kept in its pending approvals",
    )
    return "pending_center"


def find_duplicate(db: Session, req: PermissionRequest) -> Optional[PermissionRequest]:
    """An older question that is still open for exactly the same action, asked from the same place (same app, same
    conversation, same PC). Asking again would give the user two prompts for one decision."""
    if not req.approved_action_hash:
        return None
    q = db.query(PermissionRequest).filter(
        PermissionRequest.id != req.id,
        PermissionRequest.user_id == req.user_id,
        PermissionRequest.status == "pending",
        PermissionRequest.approved_action_hash == req.approved_action_hash,
        PermissionRequest.execution_device_id == req.execution_device_id,
        PermissionRequest.category == req.category,
    )
    q = q.filter(
        PermissionRequest.conversation_id.is_(None)
        if req.conversation_id is None
        else PermissionRequest.conversation_id == req.conversation_id
    )
    q = q.filter(
        PermissionRequest.initiating_platform.is_(None)
        if req.initiating_platform is None
        else PermissionRequest.initiating_platform == req.initiating_platform
    )
    now = datetime.utcnow()
    for r in q.order_by(PermissionRequest.id).all():
        if r.expires_at is None or r.expires_at > now:
            return r
    return None


def record_delivery_status(
    db: Session, request_id: int, status: str, device_id: Optional[int] = None
) -> Optional[PermissionRequest]:
    """A client says it received or displayed the request. Only moves forward, only while pending, and never
    counts as an approval."""
    order = {"unrouted": 0, "pending_center": 1, "rerouted": 1, "delivered": 2, "displayed": 3}
    if status not in ("delivered", "displayed"):
        raise ValueError("a client can only report delivered or displayed")
    req = db.query(PermissionRequest).filter(PermissionRequest.id == request_id).first()
    if req is None or req.status != "pending":
        return req
    if order.get(status, 0) > order.get(req.routing_status or "unrouted", 0):
        _set_routing(db, req, status, status, device_id=device_id)
    return req


async def resolve_fallback(db: Session, request_id: int) -> str:
    """Tries again to show a request that was kept in the pending center (e.g. the app has reconnected)."""
    req = db.query(PermissionRequest).filter(PermissionRequest.id == request_id).first()
    if req is None or req.status != "pending":
        return "closed"
    command = db.query(Command).filter(Command.id == req.command_id).first()
    if command is None:
        return "closed"
    try:
        plan = json.loads(command.execution_plan or "{}")
    except Exception:
        plan = {}
    route = {
        "ui_route": req.preferred_ui_route,
        "fallback_ui_route": req.fallback_ui_route,
        "execution_requirement": req.execution_requirement,
    }
    return await deliver_request(db, req, command, plan, route, {})


def get_pending_requests(
    db: Session,
    user_id: int,
    device_id: Optional[int] = None,
    platform: Optional[str] = None,
    conversation_id: Optional[int] = None,
) -> list:
    """Open requests from the database (the source of truth, not the WebSocket), newest first. With a platform,
    only the ones that app started (plus those whose origin is unknown); with a device, that PC's."""
    q = db.query(PermissionRequest).filter(PermissionRequest.user_id == user_id, PermissionRequest.status == "pending")
    if device_id is not None:
        q = q.filter(
            (PermissionRequest.execution_device_id == device_id) | (PermissionRequest.initiating_device_id == device_id)
        )
    if conversation_id is not None:
        q = q.filter(PermissionRequest.conversation_id == conversation_id)
    now = datetime.utcnow()
    out = []
    for r in q.order_by(PermissionRequest.created_at.desc()).all():
        if r.expires_at is not None and r.expires_at <= now:
            continue
        if platform and r.initiating_platform not in (None, platform) and r.routing_status != "rerouted":
            continue
        out.append(request_out(r))
    return out


async def redeliver_open(db: Session, device_id: int, client_kind: str, websocket) -> int:
    """An app has just (re)connected: show it the questions that are still open for it. This is what brings a
    request back after the app was closed or restarted, without the app having to ask. (An app can also read
    GET /permissions/pending.) The same request is never duplicated on screen: apps match on request_id."""
    platform = "mobile" if client_kind == "mobile" else "desktop"
    now = datetime.utcnow()
    rows = (
        db.query(PermissionRequest)
        .filter(PermissionRequest.execution_device_id == device_id, PermissionRequest.status == "pending")
        .order_by(PermissionRequest.id)
        .all()
    )
    sent = 0
    for r in rows:
        if r.expires_at is not None and r.expires_at <= now:
            continue
        mine = r.initiating_platform in (None, platform)
        if not mine and selection_service.get_pref(db, r.user_id, PREF_NOTIFY_OTHER) != "on":
            continue  # another app's question stays with that app unless the user allowed otherwise
        payload = {**request_out(r), "command_text": r.request_summary or "this action", "resent": True}
        try:
            await websocket.send_text(
                json.dumps(build_message("permission.request", payload, task_id=str(r.command_id)))
            )
            sent += 1
        except Exception:
            break
    return sent
