"""
The single WebSocket message envelope used on /ws/{device_id} for every kind
of traffic (commands, permission prompts, task results, heartbeats). Instead
of one socket per feature (/file_socket, /email_socket, ...), every message —
regardless of what it's about — has this same shape, and `type` says what it
is:

{
  "message_id": "msg_a1b2c3d4",
  "type": "task.execute",
  "task_id": "123",
  "timestamp": "2026-09-15T10:00:00Z",
  "payload": { ... type-specific fields ... }
}
"""

import uuid
from datetime import datetime
from typing import Optional

# The message types this system actually emits/consumes today. Kept as a flat
# list (not an enum) so a not-yet-implemented type doesn't need a code change
# to be sent — but every sender should pick a name from here.
MESSAGE_TYPES = (
    "heartbeat",
    "task.execute",
    "task.progress",
    "task.result",
    "permission.request",
    "permission.response",
    "clarification",
    "system.info",
    "notification",
    "notification.new",
    "chat.message",
    "conversation.updated",
    "execution.event",
    "device.state",
    "error",
    "agent.stop",
    "agent.resume",
    "task.waiting_selection",
    "permission.delivered",
    "permission.displayed",
    "permission.approved",
    "permission.rejected",
    "permission.expired",
    "permission.cancelled",
    "permission.invalidated",
    "permission.routing_fallback",
    "permission.resolved",
)


SCHEMA_VERSION = 1

# The event names of the published contract (docs/project-audit/architecture-and-data-flow.md). `type` keeps
# the original name, which the shipped apps listen for; `event` carries the contract name, so newer clients
# can switch to it without the server sending everything twice.
_EVENT_NAMES = {
    "chat.message": "message.created",
    "permission.request": "permission.requested",
    "permission.response": "permission.resolved",
    "device.state": "desktop.state",
    "execution.event": "agent.log",
    "task.execute": "task.created",
    "task.waiting_selection": "task.awaiting_input",
    "clarification": "task.awaiting_input",
    "heartbeat": "connection.status",
}
_TASK_END = {
    "completed": "task.completed",
    "failed": "task.failed",
    "cancelled": "task.cancelled",
    "denied": "task.cancelled",
    "interrupted": "task.failed",
}


def event_name(msg_type: str, payload: dict) -> str:
    if msg_type == "task.result":
        return _TASK_END.get(str(payload.get("status", "")).lower(), "task.progress")
    return _EVENT_NAMES.get(msg_type, msg_type)


def build_message(msg_type: str, payload: dict, task_id: Optional[str] = None) -> dict:
    message_id = f"msg_{uuid.uuid4().hex[:12]}"
    payload = payload or {}
    conversation_id = payload.get("conversation_id")
    if conversation_id is None and isinstance(payload.get("message"), dict):
        conversation_id = payload["message"].get("conversation_id")
    return {
        "v": SCHEMA_VERSION,
        "message_id": message_id,  # also the event id: clients drop one they have already handled
        "event_id": message_id,
        "type": msg_type,
        "event": event_name(msg_type, payload),
        "task_id": task_id,
        "conversation_id": conversation_id,
        "timestamp": datetime.utcnow().isoformat() + "Z",
        "payload": payload,
    }
