"""Keeps secrets out of the server logs. The WebSocket URL carries the sign-in token as ?token=… (browsers and
the apps cannot send headers on a WebSocket), and Uvicorn logs every path; tokens, passwords, codes and API keys
in any log line are replaced with "[redacted]"."""

import logging
import re

_PATTERNS = [
    re.compile(r"(?i)((?:access_|device_|refresh_)?token=)[^&\s\"']+"),
    re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._\-]+"),
    re.compile(
        r"(?i)(\"?(?:password|new_password|otp|code|api[_-]?key|secret|refresh_token|access_token)\"?\s*[:=]\s*\"?)[^\"',\s}]+"
    ),
    re.compile(r"(eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.)[A-Za-z0-9_\-]+"),  # any JWT
]


def redact(text: str) -> str:
    for p in _PATTERNS:
        text = p.sub(lambda m: m.group(1) + "[redacted]", text)
    return text


class RedactingFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        try:
            message = record.getMessage()
        except Exception:
            return True
        clean = redact(message)
        if clean != message:
            record.msg, record.args = clean, None
        return True


def _add(target) -> None:
    if not any(isinstance(x, RedactingFilter) for x in target.filters):
        target.addFilter(RedactingFilter())


def install() -> None:
    """Safe to call more than once (each logger and handler gets the filter once)."""
    for name in ("", "uvicorn", "uvicorn.access", "uvicorn.error", "neurodesk"):
        logger = logging.getLogger(name)
        _add(logger)
        for h in logger.handlers:
            _add(h)
