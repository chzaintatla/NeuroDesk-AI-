"""Phase 5: every live event carries a schema version, an event id, its contract name and its chat."""

from app.websocket.protocol import build_message


def test_envelope_fields():
    m = build_message("chat.message", {"conversation_id": 7, "message": {"id": 1}}, task_id="3")
    assert m["v"] == 1 and m["event_id"] == m["message_id"] and m["event"] == "message.created"
    assert m["conversation_id"] == 7 and m["task_id"] == "3" and m["timestamp"].endswith("Z")


def test_task_result_maps_by_status():
    assert build_message("task.result", {"status": "completed"})["event"] == "task.completed"
    assert build_message("task.result", {"status": "failed"})["event"] == "task.failed"
    assert build_message("task.result", {"status": "cancelled"})["event"] == "task.cancelled"
    assert build_message("permission.request", {})["event"] == "permission.requested"


def test_ids_are_unique():
    assert build_message("heartbeat", {})["event_id"] != build_message("heartbeat", {})["event_id"]
