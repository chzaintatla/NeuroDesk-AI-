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
)


def build_message(msg_type: str, payload: dict, task_id: Optional[str] = None) -> dict:
    return {
        "message_id": f"msg_{uuid.uuid4().hex[:12]}",
        "type": msg_type,
        "task_id": task_id,
        "timestamp": datetime.utcnow().isoformat() + "Z",
        "payload": payload,
    }
