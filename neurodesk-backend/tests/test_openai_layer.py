"""OpenAI chat layer: schemas from the registry, native tool calling, error handling, cost tracking and the agent loop.
Everything is mocked: no network and no real key."""

import asyncio
import json
from types import SimpleNamespace

import httpx
import openai
import pytest

from app.agents import agent_loop, openai_planner, tool_planner
from app.core.config import settings
from app.database.db import SessionLocal
from app.services import openai_client
from app.tools import openai_schema, registry


def _resp(model="gpt-5-mini", content=None, calls=(), prompt=1000, cached=200, completion=300, reasoning=100):
    tcs = [
        SimpleNamespace(
            id=f"call_{i}", function=SimpleNamespace(name=n, arguments=json.dumps(a) if not isinstance(a, str) else a)
        )
        for i, (n, a) in enumerate(calls)
    ]
    msg = SimpleNamespace(content=content, tool_calls=tcs or None)
    usage = SimpleNamespace(
        prompt_tokens=prompt,
        completion_tokens=completion,
        prompt_tokens_details=SimpleNamespace(cached_tokens=cached),
        completion_tokens_details=SimpleNamespace(reasoning_tokens=reasoning),
    )
    return SimpleNamespace(
        model=model, choices=[SimpleNamespace(message=msg, finish_reason="tool_calls" if tcs else "stop")], usage=usage
    )


def _status_error(cls, status, body=None, msg="boom"):
    req = httpx.Request("POST", "https://api.openai.com/v1/chat/completions")
    return cls(msg, response=httpx.Response(status, request=req, headers={}), body=body)


class FakeClient:
    def __init__(self, *outcomes):
        self.outcomes = list(outcomes)
        self.calls = []
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def with_options(self, **kw):
        return self

    async def create(self, **params):
        self.calls.append(params)
        out = self.outcomes.pop(0)
        if isinstance(out, Exception):
            raise out
        return out


@pytest.fixture()
def fake(monkeypatch):
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "sk-test-not-real-0000000000")
    monkeypatch.setattr(settings, "OPENAI_MAX_RETRIES", 2)
    box = {}

    def install(*outcomes):
        box["c"] = FakeClient(*outcomes)
        monkeypatch.setattr(openai_client, "_get_client", lambda: box["c"])
        return box["c"]

    monkeypatch.setattr(asyncio, "sleep", _no_sleep)
    return install


async def _no_sleep(_):
    return None


# ------------------------------------------------------------------ schema


def test_every_registry_tool_is_exposed_once_with_valid_names():
    tools = openai_schema.all_tools()
    names = [t["function"]["name"] for t in tools]
    assert len(names) == len(set(names))
    for t in registry._T:
        assert openai_schema.to_function_name(t.name) in names
    assert len(names) == len(registry._T) + 2
    assert all(__import__("re").fullmatch(r"[A-Za-z0-9_-]{1,64}", n) for n in names)
    assert all(openai_schema.to_registry_name(openai_schema.to_function_name(t.name)) == t.name for t in registry._T)


def test_schema_types_and_enums():
    fns = {t["function"]["name"]: t["function"]["parameters"] for t in openai_schema.all_tools()}
    assert fns["system__set_volume"]["properties"]["level"]["type"] == "number"
    assert fns["window__snap"]["properties"]["position"]["enum"] == ["left", "right", "top", "bottom", "maximize"]
    assert fns["folder__create"]["required"] == ["path"]
    assert all(p["additionalProperties"] is False for p in fns.values())


def test_validate_rejects_bad_arguments():
    ok, why = openai_schema.validate("folder__create", {"path": "F:\\x"})
    assert ok == {"path": "F:\\x"} and why is None
    assert openai_schema.validate("folder__create", {})[1]
    assert "no argument" in openai_schema.validate("folder__create", {"path": "a", "evil": "1"})[1]
    assert "one of" in openai_schema.validate("window__snap", {"name": "x", "position": "diagonal"})[1]
    assert openai_schema.validate("system__set_volume", {"level": "abc"})[1]
    assert openai_schema.validate("system__set_volume", {"level": "40"})[0] == {"level": 40}
    assert openai_schema.validate("rm__rf", {})[1]
    assert openai_schema.validate("folder__create", None)[1]


# ------------------------------------------------------------------ the client


def test_chat_returns_tool_calls_usage_and_cost(fake):
    c = fake(_resp(calls=[("app__open", {"name": "Chrome"})]))
    res = openai_client.chat_sync([{"role": "user", "content": "open chrome"}], tools=openai_schema.all_tools())
    assert res.tool_calls[0]["name"] == "app__open" and res.tool_calls[0]["arguments"] == {"name": "Chrome"}
    assert (res.prompt_tokens, res.cached_tokens, res.completion_tokens, res.reasoning_tokens) == (1000, 200, 300, 100)
    # 800 uncached * .25 + 200 cached * .025 + 300 out * 2.0 per million
    assert float(res.cost_usd) == pytest.approx((800 * 0.25 + 200 * 0.025 + 300 * 2.0) / 1e6)
    p = c.calls[0]
    assert (
        p["model"] == "gpt-5-mini" and "max_completion_tokens" in p and "temperature" not in p and "max_tokens" not in p
    )


def test_usage_is_recorded_per_conversation(fake):
    fake(_resp(content="{}"), _resp(content="{}"))
    openai_client.current_conversation.set(987654)
    openai_client.chat_sync([{"role": "user", "content": "json"}], json_mode=True, purpose="json")
    openai_client.chat_sync([{"role": "user", "content": "json"}], json_mode=True, purpose="json")
    db = SessionLocal()
    try:
        s = openai_client.usage_summary(db, 987654)
    finally:
        db.close()
    assert s["calls"] == 2 and s["prompt_tokens"] == 2000 and s["cost_usd"] > 0
    openai_client.current_conversation.set(None)


def test_model_comes_from_settings_and_is_never_swapped(fake, monkeypatch):
    monkeypatch.setattr(settings, "OPENAI_MODEL", "gpt-6-nonexistent")
    c = fake(
        _status_error(
            openai.NotFoundError, 404, {"code": "model_not_found"}, "The model gpt-6-nonexistent does not exist"
        )
    )
    with pytest.raises(openai_client.OpenAIError) as e:
        openai_client.chat_sync([{"role": "user", "content": "x"}])
    assert e.value.code == "unsupported_model" and len(c.calls) == 1 and c.calls[0]["model"] == "gpt-6-nonexistent"


@pytest.mark.parametrize(
    "exc,code,calls",
    [
        (_status_error(openai.AuthenticationError, 401, {"code": "invalid_api_key"}), "invalid_key", 1),
        (
            _status_error(
                openai.RateLimitError, 429, {"code": "insufficient_quota"}, "You exceeded your current quota"
            ),
            "insufficient_quota",
            1,
        ),
        (_status_error(openai.BadRequestError, 400, {"code": "x"}), "bad_request", 1),
    ],
)
def test_permanent_errors_are_not_retried(fake, exc, code, calls):
    c = fake(exc)
    with pytest.raises(openai_client.OpenAIError) as e:
        openai_client.chat_sync([{"role": "user", "content": "x"}])
    assert e.value.code == code and len(c.calls) == calls
    assert e.value.message and "sk-" not in e.value.message


def test_transient_errors_are_retried_then_succeed(fake):
    req = httpx.Request("POST", "https://api.openai.com")
    c = fake(
        openai.APIConnectionError(request=req), _status_error(openai.InternalServerError, 500), _resp(content="hi")
    )
    assert openai_client.chat_sync([{"role": "user", "content": "x"}]).text == "hi"
    assert len(c.calls) == 3


def test_transient_errors_give_up_after_the_retry_limit(fake):
    req = httpx.Request("POST", "https://api.openai.com")
    c = fake(*[openai.APITimeoutError(request=req)] * 5)
    with pytest.raises(openai_client.OpenAIError) as e:
        openai_client.chat_sync([{"role": "user", "content": "x"}])
    assert e.value.code == "timeout" and len(c.calls) == 3


def test_secrets_are_scrubbed_from_error_detail():
    e = openai_client.OpenAIError("invalid_key", "Incorrect API key provided: sk-abcdefghijklmnop1234")
    assert "sk-abcdefghijklmnop1234" not in e.detail


def test_no_key_is_reported(monkeypatch):
    monkeypatch.setattr(settings, "OPENAI_API_KEY", "")
    assert not openai_client.enabled()
    with pytest.raises(openai_client.OpenAIError) as e:
        openai_client.chat_sync([{"role": "user", "content": "x"}])
    assert e.value.code == "no_key"


def test_llm_json_uses_openai_and_maps_errors(fake):
    from app.services import ai_service

    fake(_resp(content='{"a": 1}'))
    assert json.loads(ai_service.llm_json([{"role": "user", "content": "give json"}])) == {"a": 1}
    fake(_status_error(openai.RateLimitError, 429, {"code": "insufficient_quota"}, "quota"))
    assert (
        ai_service.llm_json([{"role": "user", "content": "json"}]) is None
        and ai_service.last_error == "insufficient_quota"
    )


# ------------------------------------------------------------------ planning


def _plan(fake, text, *outcomes):
    fake(*outcomes)
    return openai_planner.plan("", text)


def test_open_app(fake):
    p = _plan(fake, "open chrome", _resp(calls=[("app__open", {"name": "Chrome"})]))
    assert (
        p["type"] == "calls"
        and p["calls"] == [{"tool": "app.open", "arguments": {"name": "Chrome"}}]
        and p["agent"]["iter"] == 0
    )


def test_browser_navigation_and_search(fake):
    p = _plan(
        fake,
        "go to github.com then search python on youtube",
        _resp(
            calls=[
                ("browser__open", {"url": "github.com"}),
                ("browser__search", {"query": "python", "site": "youtube"}),
            ]
        ),
    )
    assert [c["tool"] for c in p["calls"]] == ["browser.open", "browser.search"]
    # the planner leaves the browser out (the orchestrator asks the user); with one chosen, each call builds from the registry templates
    for c in p["calls"]:
        registry.build(c["tool"], {**c["arguments"], "browser": "chrome"})


def test_folder_and_file_creation_and_multistep(fake):
    p = _plan(
        fake,
        "make folder demo and a notes.txt in it",
        _resp(
            calls=[
                ("folder__create", {"path": "F:\\demo"}),
                ("file__create", {"path": "F:\\demo\\notes.txt", "content": "hi"}),
            ]
        ),
    )
    assert [c["tool"] for c in p["calls"]] == ["folder.create", "file.create"]
    for c in p["calls"]:
        registry.build(c["tool"], c["arguments"])


def test_screenshot(fake):
    p = _plan(fake, "take a screenshot", _resp(calls=[("screenshot__desktop", {})]))
    assert p["calls"][0]["tool"] == "screenshot.desktop"


def test_invalid_and_unknown_calls_are_dropped(fake):
    p = _plan(fake, "x", _resp(calls=[("format__disk", {}), ("folder__create", {"nope": 1})]))
    assert p["type"] == "failed" and p["reason"] == "no_valid_tool"
    p = _plan(fake, "x", _resp(calls=[("format__disk", {}), ("app__open", {"name": "Notepad"})]))
    assert [c["tool"] for c in p["calls"]] == ["app.open"]


def test_model_written_shell_is_flagged_for_approval(fake):
    p = _plan(fake, "clear temp", _resp(calls=[("terminal__run", {"command": "Get-ChildItem $env:TEMP"})]))
    assert p["calls"][0]["arguments"]["ai_generated"] is True


def test_ambiguous_instruction_asks(fake):
    p = _plan(
        fake,
        "do the thing",
        _resp(calls=[("ask_user", {"question": "Which thing?", "options": ["Open Chrome", "Open VS Code"]})]),
    )
    assert p["type"] == "clarify" and p["options"] == ["Open Chrome", "Open VS Code"]


def test_unsafe_and_plain_answer(fake):
    p = _plan(
        fake,
        "turn off defender",
        _resp(calls=[("cannot_do", {"kind": "unsafe", "reason": "That would switch off protection."})]),
    )
    assert p["type"] == "unsafe"
    p = _plan(fake, "what can you do", _resp(content="I can open apps and files."))
    assert p == {"type": "answer", "text": "I can open apps and files."}


def test_api_failures_become_clear_planner_failures(fake):
    p = _plan(fake, "open chrome", _status_error(openai.RateLimitError, 429, {"code": "insufficient_quota"}, "quota"))
    assert p["type"] == "failed" and p["reason"] == "ai_no_credit"
    p = _plan(fake, "open chrome", _status_error(openai.AuthenticationError, 401))
    assert p["reason"] == "ai_bad_key"
    from app.api.commands import _NOT_UNDERSTOOD

    for r in ("ai_no_credit", "ai_bad_key", "ai_bad_model", "ai_network"):
        assert _NOT_UNDERSTOOD[r]


def test_planner_entry_uses_openai_only_when_a_key_is_set(fake, monkeypatch):
    fake(_resp(calls=[("app__open", {"name": "Notepad"})]))
    db = SessionLocal()
    try:
        assert tool_planner.plan(db, 1, "open notepad")["calls"][0]["tool"] == "app.open"
    finally:
        db.close()


def test_follow_up_context_reaches_the_model(fake):
    c = fake(_resp(calls=[("file__open", {"path": "F:\\a.txt"})]))
    openai_planner.plan("Conversation so far:\nUser: find a.txt\nResult: F:\\a.txt", "open it")
    sent = c.calls[0]["messages"][-1]["content"]
    assert "F:\\a.txt" in sent and sent.endswith("Request: open it")


# ------------------------------------------------------------------ agent loop


class _Cmd:
    id = 5
    command = "find notes.txt and open it"
    device_id = 1


async def _noop(*a, **k):
    return None


def _loop(status, tool, agent, fake_result, monkeypatch, plan_extra=None):
    started = []

    async def run_calls(db, user, device_id, text, calls, conv, source, index, chained_from=None, agent=None):
        started.append((calls, agent, chained_from))

    posted = []
    monkeypatch.setattr(
        agent_loop.conversation_service,
        "add_message",
        lambda db, conv, role, text, *a, **k: posted.append(text) or SimpleNamespace(),
    )
    monkeypatch.setattr(agent_loop.conversation_service, "push_message", _noop)
    plan = {"agent": agent, **(plan_extra or {})}
    result = {"success": status == "completed", "tool": tool, "message": "msg"}
    ok = asyncio.run(
        agent_loop.continue_after(
            None,
            SimpleNamespace(id=1),
            _Cmd(),
            plan,
            status,
            "F:\\x\\notes.txt",
            SimpleNamespace(id=3),
            result,
            run_calls,
        )
    )
    return ok, started, posted


def test_loop_continues_after_a_read_only_step(fake, monkeypatch):
    fake(_resp(calls=[("file__open", {"path": "F:\\x\\notes.txt"})]))
    ok, started, _ = _loop(
        "completed", "file.search", {"iter": 0, "request": "find notes.txt and open it", "trace": []}, None, monkeypatch
    )
    assert ok and started[0][0][0]["tool"] == "file.open" and started[0][1]["iter"] == 1 and started[0][2] == 5


def test_loop_does_not_spend_a_model_call_after_a_plain_success(fake, monkeypatch):
    c = fake()
    ok, started, posted = _loop(
        "completed", "app.open", {"iter": 0, "request": "open chrome", "trace": []}, None, monkeypatch
    )
    assert not ok and not c.calls and not started and not posted


def test_loop_is_bounded(fake, monkeypatch):
    c = fake()
    ok, *_ = _loop(
        "failed", "file.read", {"iter": settings.AGENT_MAX_ITERATIONS, "request": "x", "trace": []}, None, monkeypatch
    )
    assert not ok and not c.calls


def test_loop_stops_on_cancel_or_denied(fake, monkeypatch):
    for st in ("cancelled", "denied"):
        c = fake()
        ok, *_ = _loop(st, "file.search", {"iter": 0, "request": "x", "trace": []}, None, monkeypatch)
        assert not ok and not c.calls


def test_failed_step_is_never_reported_as_success(fake, monkeypatch):
    fake(_resp(content="All done, the file was created!"))
    ok, started, posted = _loop(
        "failed", "file.create", {"iter": 0, "request": "make a.txt", "trace": []}, None, monkeypatch
    )
    assert ok and not started and posted[0].startswith("That step failed: msg")


def test_loop_model_failure_leaves_the_failed_task_as_is(fake, monkeypatch):
    fake(_status_error(openai.RateLimitError, 429, {"code": "insufficient_quota"}, "quota"))
    ok, started, posted = _loop("failed", "file.create", {"iter": 0, "request": "x", "trace": []}, None, monkeypatch)
    assert not ok and not started and not posted


def test_loop_ignores_requests_not_planned_by_openai(monkeypatch):
    ok, *_ = _loop("failed", "file.create", None, None, monkeypatch)
    assert not ok
