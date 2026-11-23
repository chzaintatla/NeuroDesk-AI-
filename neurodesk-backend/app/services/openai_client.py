"""The one place NeuroDesk talks to the OpenAI API (chat/planning model).

- One shared AsyncOpenAI client that lives on its own event-loop thread, so the sync callers (llm_json, used from
  worker threads) and async callers share it safely.
- Timeouts, and retries ONLY for transient errors (network, timeout, 5xx, a short rate limit). Invalid key, no credit,
  an unsupported model or a bad request are never retried.
- Every failure becomes an OpenAIError with a code and a message the chat can show. Secrets never reach the logs
  (the key is not logged; error text is scrubbed).
- Token usage and estimated cost are recorded per conversation (table llm_usage; no prompt text stored).
"""

import asyncio
import contextvars
import json
import logging
import re
import threading
import time
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any, List, Optional

import openai
from openai import AsyncOpenAI

from app.core.config import settings

log = logging.getLogger("neurodesk.openai")

# who the next calls are for; set by the chat entry point (copied into worker threads by run_in_threadpool)
current_conversation: contextvars.ContextVar = contextvars.ContextVar("llm_conversation", default=None)
current_user: contextvars.ContextVar = contextvars.ContextVar("llm_user", default=None)

MESSAGES = {
    "no_key": "The AI is not set up on the server (no OPENAI_API_KEY).",
    "invalid_key": "The AI service rejected the server's OpenAI API key. The key must be replaced in the server settings.",
    "insufficient_quota": "The OpenAI account has no credit left (insufficient quota). Add credit in the OpenAI billing page, then try again.",
    "rate_limited": "The AI service is busy (rate limit reached). Please try again in a minute.",
    "network": "I could not reach the AI service (network problem). Please try again.",
    "timeout": "The AI service did not answer in time. Please send it again.",
    "unsupported_model": "The configured AI model is not available to this OpenAI account. Check OPENAI_MODEL in the server settings.",
    "bad_request": "The AI service could not process that request.",
    "server_error": "The AI service had an internal error. Please try again.",
    "error": "The AI service failed unexpectedly.",
}
# what the older planner/commands code calls these (see _NOT_UNDERSTOOD in app/api/commands.py)
LEGACY = {"rate_limited": "rate_limited", "timeout": "timeout", "no_key": "no_key"}
TRANSIENT = {"network", "timeout", "server_error", "rate_limited"}


class OpenAIError(Exception):
    def __init__(self, code: str, detail: str = ""):
        super().__init__(MESSAGES.get(code, MESSAGES["error"]))
        self.code = code
        self.message = MESSAGES.get(code, MESSAGES["error"])
        self.detail = scrub(detail)


_SECRET = re.compile(r"(sk-[A-Za-z0-9_\-]{8,}|Bearer\s+[A-Za-z0-9_\-\.]{8,})")


def scrub(text: Any) -> str:
    """Error text with anything key-shaped removed, safe for logs."""
    return _SECRET.sub("[redacted]", str(text))[:300]


def enabled() -> bool:
    return bool((settings.OPENAI_API_KEY or "").strip())


def classify(exc: Exception) -> str:
    if isinstance(exc, openai.AuthenticationError):
        return "invalid_key"
    if isinstance(exc, openai.PermissionDeniedError):
        return "unsupported_model" if "model" in str(exc).lower() else "invalid_key"
    if isinstance(exc, openai.RateLimitError):
        body = getattr(exc, "body", None) or {}
        code = (body.get("code") if isinstance(body, dict) else None) or getattr(exc, "code", None) or ""
        if (
            code == "insufficient_quota"
            or "insufficient_quota" in str(exc)
            or "exceeded your current quota" in str(exc)
        ):
            return "insufficient_quota"
        return "rate_limited"
    if isinstance(exc, openai.NotFoundError):
        return "unsupported_model"
    if isinstance(exc, openai.BadRequestError):
        text = str(exc).lower()
        return (
            "unsupported_model"
            if ("model" in text and ("not exist" in text or "not support" in text or "not found" in text))
            else "bad_request"
        )
    if isinstance(exc, openai.APITimeoutError):
        return "timeout"
    if isinstance(exc, openai.APIConnectionError):
        return "network"
    if isinstance(exc, openai.InternalServerError):
        return "server_error"
    return "error"


# ------------------------------------------------------------------ the client, on its own loop

_loop: Optional[asyncio.AbstractEventLoop] = None
_client: Optional[AsyncOpenAI] = None
_lock = threading.Lock()


def _ensure_loop() -> asyncio.AbstractEventLoop:
    global _loop
    with _lock:
        if _loop is None or _loop.is_closed():
            _loop = asyncio.new_event_loop()
            threading.Thread(target=_loop.run_forever, name="openai-loop", daemon=True).start()
        return _loop


def _get_client() -> AsyncOpenAI:
    global _client
    key = (settings.OPENAI_API_KEY or "").strip()
    if not key:
        raise OpenAIError("no_key")
    if _client is None or getattr(_client, "_nd_key", None) != key:
        _client = AsyncOpenAI(
            api_key=key, timeout=settings.OPENAI_TIMEOUT_SECONDS, max_retries=0
        )  # retries are ours: transient only
        _client._nd_key = key
    return _client


# ------------------------------------------------------------------ results and cost


@dataclass
class Result:
    text: str = ""
    tool_calls: List[dict] = field(default_factory=list)  # [{"id", "name", "arguments": dict|None, "raw": str}]
    finish_reason: str = ""
    model: str = ""
    prompt_tokens: int = 0
    cached_tokens: int = 0
    completion_tokens: int = 0
    reasoning_tokens: int = 0
    cost_usd: Decimal = Decimal(0)
    assistant_message: Optional[dict] = None  # to append to the conversation for the next turn


def cost_of(prompt: int, cached: int, completion: int) -> Decimal:
    uncached = max(0, prompt - cached)
    m = Decimal(1_000_000)
    return (
        Decimal(str(settings.OPENAI_PRICE_INPUT_PER_M)) * uncached
        + Decimal(str(settings.OPENAI_PRICE_CACHED_INPUT_PER_M)) * cached
        + Decimal(str(settings.OPENAI_PRICE_OUTPUT_PER_M)) * completion
    ) / m


def _record(res: Result, purpose: str) -> None:
    """Adds the call to the conversation's usage. Never raises: accounting must not break a chat."""
    try:
        from app.database.db import SessionLocal
        from app.database.models import LLMUsage

        db = SessionLocal()
        try:
            db.add(
                LLMUsage(
                    user_id=current_user.get(),
                    conversation_id=current_conversation.get(),
                    model=res.model,
                    purpose=purpose,
                    prompt_tokens=res.prompt_tokens,
                    cached_tokens=res.cached_tokens,
                    completion_tokens=res.completion_tokens,
                    reasoning_tokens=res.reasoning_tokens,
                    cost_usd=str(res.cost_usd),
                )
            )
            db.commit()
        finally:
            db.close()
    except Exception as exc:
        log.info("usage not recorded: %s", scrub(exc))


def usage_summary(db, conversation_id: int) -> dict:
    """{calls, prompt_tokens, cached_tokens, completion_tokens, reasoning_tokens, cost_usd} for one conversation."""
    from app.database.models import LLMUsage

    rows = db.query(LLMUsage).filter(LLMUsage.conversation_id == conversation_id).all()
    total = sum((Decimal(r.cost_usd or "0") for r in rows), Decimal(0))
    return {
        "calls": len(rows),
        "prompt_tokens": sum(r.prompt_tokens or 0 for r in rows),
        "cached_tokens": sum(r.cached_tokens or 0 for r in rows),
        "completion_tokens": sum(r.completion_tokens or 0 for r in rows),
        "reasoning_tokens": sum(r.reasoning_tokens or 0 for r in rows),
        "cost_usd": float(round(total, 6)),
    }


# ------------------------------------------------------------------ the call


def _is_reasoning(model: str) -> bool:
    return bool(re.match(r"^(gpt-5|o\d)", model or ""))


def _parse_args(raw: str) -> Optional[dict]:
    try:
        data = json.loads(raw or "{}")
    except Exception:
        return None
    return data if isinstance(data, dict) else None


async def chat(
    messages: list,
    *,
    tools: Optional[list] = None,
    json_mode: bool = False,
    max_tokens: Optional[int] = None,
    purpose: str = "plan",
    timeout: Optional[float] = None,
    budget: float = 60.0,
    parallel_tool_calls: bool = True,
) -> Result:
    """One model turn. Raises OpenAIError (never a raw SDK exception)."""
    client = _get_client()
    model = settings.OPENAI_MODEL
    params: dict = {
        "model": model,
        "messages": messages,
        "max_completion_tokens": min(
            int(max_tokens or settings.OPENAI_MAX_OUTPUT_TOKENS), settings.OPENAI_MAX_OUTPUT_TOKENS
        ),
    }
    if _is_reasoning(model) and settings.OPENAI_REASONING_EFFORT:
        params["reasoning_effort"] = settings.OPENAI_REASONING_EFFORT
    if tools:
        params["tools"] = tools
        params["parallel_tool_calls"] = parallel_tool_calls
    elif json_mode:
        params["response_format"] = {"type": "json_object"}
    deadline = time.monotonic() + budget
    attempt = 0
    while True:
        attempt += 1
        left = deadline - time.monotonic()
        if left < 2:
            raise OpenAIError("timeout")
        try:
            resp = await client.with_options(
                timeout=min(timeout or settings.OPENAI_TIMEOUT_SECONDS, left)
            ).chat.completions.create(**params)
            break
        except Exception as exc:
            code = classify(exc)
            log.warning(
                "OpenAI call failed (%s, attempt %d, model %s): %s: %s",
                code,
                attempt,
                model,
                type(exc).__name__,
                scrub(exc),
            )
            if code not in TRANSIENT or attempt > settings.OPENAI_MAX_RETRIES:
                raise OpenAIError(code, str(exc))
            wait = 0.5 * (2 ** (attempt - 1))
            if code == "rate_limited":  # honour a short Retry-After, give up on a long one
                try:
                    wait = float(exc.response.headers.get("retry-after"))
                except Exception:
                    pass
                if wait > 8:
                    raise OpenAIError(code, str(exc))
            await asyncio.sleep(min(wait, max(0.0, deadline - time.monotonic() - 2)))
    msg = resp.choices[0].message
    usage = getattr(resp, "usage", None)
    prompt = getattr(usage, "prompt_tokens", 0) or 0
    completion = getattr(usage, "completion_tokens", 0) or 0
    cached = getattr(getattr(usage, "prompt_tokens_details", None), "cached_tokens", 0) or 0
    reasoning = getattr(getattr(usage, "completion_tokens_details", None), "reasoning_tokens", 0) or 0
    calls = [
        {
            "id": c.id,
            "name": c.function.name,
            "raw": c.function.arguments or "",
            "arguments": _parse_args(c.function.arguments),
        }
        for c in (getattr(msg, "tool_calls", None) or [])
        if getattr(c, "function", None)
    ]
    assistant = {"role": "assistant", "content": msg.content or None}
    if calls:
        assistant["tool_calls"] = [
            {"id": c["id"], "type": "function", "function": {"name": c["name"], "arguments": c["raw"]}} for c in calls
        ]
    res = Result(
        text=(msg.content or ""),
        tool_calls=calls,
        finish_reason=resp.choices[0].finish_reason or "",
        model=getattr(resp, "model", None) or model,
        prompt_tokens=prompt,
        cached_tokens=cached,
        completion_tokens=completion,
        reasoning_tokens=reasoning,
        cost_usd=cost_of(prompt, cached, completion),
        assistant_message=assistant,
    )
    _record(res, purpose)
    log.info(
        "openai %s: %s in (%s cached) / %s out (%s reasoning) tokens, ~$%.5f",
        purpose,
        prompt,
        cached,
        completion,
        reasoning,
        res.cost_usd,
    )
    return res


async def chat_async(*args, **kwargs) -> Result:
    """chat() for async callers; runs on the client's own loop."""
    fut = asyncio.run_coroutine_threadsafe(chat(*args, **kwargs), _ensure_loop())
    return await asyncio.wrap_future(fut)


def chat_sync(*args, **kwargs) -> Result:
    """chat() for worker threads (not the event-loop thread)."""
    return asyncio.run_coroutine_threadsafe(chat(*args, **kwargs), _ensure_loop()).result(
        timeout=kwargs.get("budget", 60.0) + 15
    )
