"""Live permission events (WebSocket). They keep the screens in step; they are never the source of truth.

PostgreSQL holds the requests and decisions. A client that missed an event (it was closed, offline, or
restarted) re-reads GET /permissions/pending and gets the same answer. Events carry ids, status and the
routing target only -- never the task's script, a form value, a file's content or a credential -- and go only
to the sockets of the PC the user already authenticated for.

  permission.request           a question to show (also delivered as before; contract name permission.requested)
  permission.delivered         the server handed it to the app it belongs to
  permission.displayed         that app reported it is on screen (never an approval)
  permission.approved          the user approved (the other app can drop its card)
  permission.rejected          the user rejected
  permission.expired           nobody answered in time
  permission.cancelled         the task or request was cancelled before an answer
  permission.invalidated       the task changed after it was shown; a new request replaces it
  permission.routing_fallback  the app that started the task was not connected
"""

from typing import Optional

from app.database.models import PermissionRequest
from app.websocket.manager import manager
from app.websocket.protocol import build_message

EVENTS = ("delivered", "displayed", "approved", "rejected", "expired", "cancelled", "invalidated")


def payload_of(req: PermissionRequest, **extra) -> dict:
    return {
        "request_id": req.id,
        "task_id": req.task_id or req.command_id,
        "command_id": req.command_id,
        "conversation_id": req.conversation_id,
        "status": req.status,
        "routing_status": req.routing_status,
        "target_device_id": req.execution_device_id,
        "ui_route": req.preferred_ui_route,
        **extra,
    }


async def publish(req: PermissionRequest, event: str, device_id: Optional[int] = None, **extra) -> None:
    """Tell the apps on this PC's channel. `device_id` overrides the request's execution device."""
    if event not in EVENTS:
        raise ValueError(f"unknown permission event: {event}")
    target = device_id if device_id is not None else req.execution_device_id
    if target is None:
        return
    await manager.send_to_device(
        build_message(f"permission.{event}", payload_of(req, **extra), task_id=str(req.task_id or req.command_id)),
        target,
    )
