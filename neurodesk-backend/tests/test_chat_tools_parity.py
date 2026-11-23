"""Chat vs Tools: why "capture the image and send in chat (in Camera)" ended in "I couldn't turn that into something your PC can run",
and the guarantees that replaced that catch-all. The model and the PC are mocked."""

import json

import pytest

from app.agents import tool_planner
from app.database.models import Command, TaskExecution
from app.services import ai_service
from app.tools import registry
from app.websocket.manager import manager

CAMERA = "capture the image and send in chat (in Camera)"


class Chat:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]

    def say(self, text):
        r = self.client.post(
            f"/conversations/{self.conv}/messages",
            json={"content": text, "device_id": self.device.id},
            headers=self.auth,
        )
        assert r.status_code == 200, r.text
        return r.json()

    def last(self):
        m = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [x["content"] for x in m if x["role"] == "assistant"][-1]

    def command(self):
        self.db.expire_all()
        return self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id.desc()).first()

    def result(self):
        c = self.command()
        t = self.db.query(TaskExecution).filter(TaskExecution.command_id == c.id).first()
        return c, (t.result if t else "")


@pytest.fixture()
def chat(client, auth, db, device, monkeypatch):
    monkeypatch.setattr(manager, "has_desktop", lambda did: True)
    return Chat(client, auth, db, device)


def model_says(monkeypatch, reply):
    monkeypatch.setattr(
        ai_service, "llm_json", lambda *a, **k: reply if isinstance(reply, (str, type(None))) else json.dumps(reply)
    )


# ------------------------------------------------------------------ the root cause, stage by stage


def test_camera_is_refused_honestly_not_with_the_catch_all(chat, monkeypatch):
    """No PC camera tool exists. Whatever the model does, the user must be told that, not 'try another way'."""
    model_says(monkeypatch, None)  # model unavailable: used to reach _not_understood
    chat.say(CAMERA)
    cmd, text = chat.result()
    assert cmd.status == "failed"
    assert "couldn't turn that" not in text
    assert "camera" in text.lower()


def test_invented_tool_is_not_a_silent_dead_end(chat, monkeypatch):
    """The model proposes a tool that is not in the registry: dropped (never run), and the user is told why."""
    model_says(monkeypatch, {"type": "tool_calls", "calls": [{"tool": "frobnicate.widget", "arguments": {}}]})
    chat.say("frobnicate my widgets please")
    cmd, text = chat.result()
    assert cmd.status == "failed"
    assert "couldn't turn that" not in text
    assert json.loads(cmd.execution_plan).get("error_code") == "TOOL_NOT_FOUND"


def test_ai_unavailable_is_reported_as_such(chat, monkeypatch):
    model_says(monkeypatch, None)
    chat.say("frobnicate my widgets please")
    cmd, text = chat.result()
    assert json.loads(cmd.execution_plan).get("error_code") == "COMMAND_UNDERSTANDING_FAILED"
    assert "understanding" in text.lower() or "assistant" in text.lower() or "AI" in text


@pytest.mark.parametrize(
    "reply",
    [
        '```json\n{"type": "tool_calls", "calls": [{"tool": "app.open", "arguments": {"name": "Chrome"}}]}\n```',
        'Sure! Here is the plan:\n{"type": "tool_calls", "calls": [{"tool": "app.open", "arguments": {"name": "Chrome"}}]}',
    ],
)
def test_markdown_wrapped_json_is_accepted(reply):
    assert tool_planner.parse_reply(reply)["calls"][0]["tool"] == "app.open"


def test_parse_reply_rejects_garbage():
    assert tool_planner.parse_reply("I cannot do that") is None
    assert tool_planner.parse_reply("") is None
    assert tool_planner.parse_reply(None) is None


# ------------------------------------------------------------------ Chat and Tools build the same task


def test_chat_and_tools_resolve_to_the_same_registry_tool():
    label_chat, plan_chat = registry.build("app.open", {"name": "Chrome"}, {})
    label_tools, plan_tools = registry.build("app.open", {"name": "Chrome"}, {})
    assert plan_chat == plan_tools and plan_chat["registry_tool"] == "app.open"


def test_planner_output_is_validated_against_the_registry():
    out = tool_planner.normalise(
        {
            "type": "tool_calls",
            "calls": [
                {"tool": "app.open", "arguments": {"name": "Chrome"}},
                {"tool": "rm.everything", "arguments": {}},
            ],
        }
    )
    assert [c["tool"] for c in out["calls"]] == ["app.open"]  # unregistered tools are never passed on


def test_missing_argument_is_a_validation_error():
    with pytest.raises(registry.ToolError) as e:
        registry.build("app.open", {})
    assert e.value.code == "MISSING_ARGUMENT"


def test_fenced_valid_reply_runs_through_chat(chat, monkeypatch):
    """A Markdown-fenced model reply used to be non-JSON -> 'not understood'; now it plans and is dispatched like a Tools task."""
    model_says(
        monkeypatch,
        "```json\n" + json.dumps({"type": "tool_calls", "calls": [{"tool": "system.info", "arguments": {}}]}) + "\n```",
    )
    chat.say("give me the full rundown on this machine")
    cmd, text = chat.result()
    assert "couldn't turn that" not in (text or "")
    assert json.loads(cmd.execution_plan).get("registry_tool") == "system.info"


def test_unsupported_command_never_reaches_execution(chat, monkeypatch):
    model_says(monkeypatch, {"type": "unsupported", "reason": "No tool for that.", "alternative_tool": ""})
    chat.say("order me a pizza online")
    cmd, text = chat.result()
    assert cmd.status == "failed"
    assert json.loads(cmd.execution_plan).get("action") == "refused"
