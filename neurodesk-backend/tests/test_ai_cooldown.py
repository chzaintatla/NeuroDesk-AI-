"""A model that is rate limited (or just timed out) is left alone for a while, so the next commands answer from the rules at once
instead of each waiting for the same 429 / timeout (this was the 68-second tail in the held-out measurement)."""
import httpx
import pytest
from openai import APITimeoutError, NotFoundError, RateLimitError

from app.services import ai_service


class _Completions:
    def __init__(self, behaviours):
        self.behaviours, self.calls = behaviours, []

    def create(self, **kw):
        self.calls.append(kw["model"])
        b = self.behaviours[kw["model"]]
        if isinstance(b, Exception):
            raise b
        return type("R", (), {"choices": [type("C", (), {"message": type("M", (), {"content": b})()})()]})()


class _Client:
    def __init__(self, behaviours):
        self.options = []
        self.chat = type("Chat", (), {})()
        self.chat.completions = _Completions(behaviours)

    def with_options(self, **kw):
        self.options.append(kw)
        return self


def _limited(retry_after=None):
    req = httpx.Request("POST", "https://api.groq.com/x")
    headers = {"retry-after": str(retry_after)} if retry_after is not None else {}
    return RateLimitError("slow down", response=httpx.Response(429, request=req, headers=headers), body=None)


@pytest.fixture(autouse=True)
def _clean(monkeypatch):
    ai_service._cool.clear()
    ai_service._cool_why.clear()
    yield
    ai_service._cool.clear()
    ai_service._cool_why.clear()


def _use(monkeypatch, behaviours):
    client = _Client(behaviours)
    monkeypatch.setattr(ai_service, "_get_groq_client", lambda: client)
    _use.client = client
    return client.chat.completions


def test_a_rate_limited_model_is_skipped_until_its_cooldown_ends(monkeypatch):
    calls = _use(monkeypatch, {"m1": _limited(), "m2": '{"ok": 1}'})
    assert ai_service.llm_json([], models=["m1", "m2"]) == '{"ok": 1}'
    assert calls.calls == ["m1", "m2"]                                  # first time: m1 said no, m2 answered
    assert ai_service.llm_json([], models=["m1", "m2"]) == '{"ok": 1}'
    assert calls.calls == ["m1", "m2", "m2"]                            # now m1 is not even tried


def test_when_every_model_is_cooling_down_it_returns_at_once_and_says_why(monkeypatch):
    calls = _use(monkeypatch, {"m1": _limited()})
    assert ai_service.llm_json([], models=["m1"]) is None
    assert ai_service.last_error == "rate_limited"
    assert ai_service.llm_json([], models=["m1"]) is None               # no second network call
    assert calls.calls == ["m1"] and ai_service.last_error == "rate_limited"


def test_the_cooldown_follows_retry_after_and_then_ends(monkeypatch):
    calls = _use(monkeypatch, {"m1": _limited(retry_after=5)})
    clock = [1000.0]
    monkeypatch.setattr(ai_service.time, "monotonic", lambda: clock[0])
    ai_service.llm_json([], models=["m1"])
    clock[0] += 4
    ai_service.llm_json([], models=["m1"])
    assert calls.calls == ["m1"]                                        # still cooling at +4s
    clock[0] += 2
    ai_service.llm_json([], models=["m1"])
    assert calls.calls == ["m1", "m1"]                                  # tried again at +6s


def test_a_timeout_pauses_that_model_briefly(monkeypatch):
    calls = _use(monkeypatch, {"m1": APITimeoutError(request=httpx.Request("POST", "https://api.groq.com/x"))})
    assert ai_service.llm_json([], models=["m1"]) is None and ai_service.last_error == "timeout"
    assert ai_service.llm_json([], models=["m1"]) is None and ai_service.last_error == "timeout"
    assert calls.calls == ["m1"]


def test_a_plain_error_does_not_start_a_cooldown(monkeypatch):
    calls = _use(monkeypatch, {"m1": RuntimeError("boom")})
    ai_service.llm_json([], models=["m1"])
    ai_service.llm_json([], models=["m1"])
    assert calls.calls == ["m1", "m1"]


def test_every_request_has_its_own_timeout_and_no_hidden_retries(monkeypatch):
    _use(monkeypatch, {"m1": '{"ok": 1}'})
    ai_service.llm_json([], models=["m1"])
    ai_service.llm_json([], models=["m1"], timeout=8.0)
    first, second = _use.client.options
    assert first == {"timeout": ai_service.CALL_TIMEOUT, "max_retries": 0}
    assert second == {"timeout": 8.0, "max_retries": 0}


def test_the_whole_call_stays_within_its_budget_across_models(monkeypatch):
    err = APITimeoutError(request=httpx.Request("POST", "https://api.groq.com/x"))
    calls = _use(monkeypatch, {"m1": err, "m2": err, "m3": err, "m4": '{"ok": 1}'})
    clock = [1000.0]
    monkeypatch.setattr(ai_service.time, "monotonic", lambda: clock[0])
    real_create = calls.create

    def slow(**kw):                                # each request that times out has used its whole timeout
        try:
            return real_create(**kw)
        finally:
            clock[0] += _use.client.options[-1]["timeout"]
    calls.create = slow
    assert ai_service.llm_json([], models=["m1", "m2", "m3", "m4"], budget=30.0) is None
    assert ai_service.last_error == "timeout"
    assert calls.calls == ["m1", "m2"]            # 20 s + 10 s used the 30 s; m3 and m4 are not tried
    assert [o["timeout"] for o in _use.client.options] == [20.0, 10.0]


def test_a_model_the_key_cannot_use_is_left_out_for_an_hour(monkeypatch):
    gone = NotFoundError("no such model", response=httpx.Response(404, request=httpx.Request("POST", "https://api.groq.com/x")), body=None)
    calls = _use(monkeypatch, {"old": gone, "new": '{"ok": 1}'})
    assert ai_service.llm_json([], models=["old", "new"]) == '{"ok": 1}'
    assert ai_service.llm_json([], models=["old", "new"]) == '{"ok": 1}'
    assert calls.calls == ["old", "new", "new"]                          # "old" was asked once, not on every command
    assert ai_service._cool["old"] - ai_service.time.monotonic() > 3000
