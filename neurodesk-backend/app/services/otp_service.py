"""One-time email codes (sign-up verification and password reset): random, hashed at rest,
expiring, attempt-limited, and rate-limited for resend.

Each purpose ("otp" or "reset") has its own set of columns on the user, so a reset code can
never be used to verify an email, or the other way round."""

import hashlib
import hmac
import math
import secrets
from datetime import datetime, timedelta

from app.core.config import settings

# kind -> (code, expires_at, sent_at, attempts) column names on User
_FIELDS = {
    "otp": ("otp_code", "otp_expires_at", "otp_sent_at", "otp_attempts"),
    "reset": ("reset_code", "reset_expires_at", "reset_sent_at", "reset_attempts"),
}


def generate_otp() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"  # CSPRNG, keeps leading zeros


def hash_otp(email: str, otp: str, kind: str = "otp") -> str:
    # Keyed with SECRET_KEY and bound to the email (and purpose), so a leaked DB row can't be
    # brute-forced offline without the key, or reused across accounts.
    tag = "" if kind == "otp" else f"{kind}:"
    return hmac.new(settings.SECRET_KEY.encode(), f"{tag}{email.lower()}:{otp}".encode(), hashlib.sha256).hexdigest()


def issue_otp(user, kind: str = "otp") -> str:
    """Create a fresh code on `user` (caller commits) and return the plaintext to email."""
    code_f, exp_f, sent_f, att_f = _FIELDS[kind]
    otp = generate_otp()
    now = datetime.utcnow()
    setattr(user, code_f, hash_otp(user.email, otp, kind))
    setattr(user, exp_f, now + timedelta(minutes=settings.OTP_EXPIRE_MINUTES))
    setattr(user, sent_f, now)
    setattr(user, att_f, 0)
    return otp


def clear_code(user, kind: str = "otp") -> None:
    code_f, exp_f, _sent, att_f = _FIELDS[kind]
    setattr(user, code_f, None)
    setattr(user, exp_f, None)
    setattr(user, att_f, 0)


def seconds_until_resend(user, kind: str = "otp") -> int:
    sent = getattr(user, _FIELDS[kind][2])
    if not sent:
        return 0
    wait = timedelta(seconds=settings.OTP_RESEND_COOLDOWN_SECONDS) - (datetime.utcnow() - sent)
    return max(0, math.ceil(wait.total_seconds()))


def check_otp(user, otp: str, kind: str = "otp") -> str:
    """Returns 'ok', 'expired', 'locked' or 'invalid'. Counts failed attempts on `user`."""
    code_f, exp_f, _sent, att_f = _FIELDS[kind]
    code, expires, attempts = getattr(user, code_f), getattr(user, exp_f), getattr(user, att_f) or 0
    if not code or not expires:
        return "expired"
    if datetime.utcnow() > expires:
        return "expired"
    if attempts >= settings.OTP_MAX_ATTEMPTS:
        return "locked"
    if hmac.compare_digest(code, hash_otp(user.email, (otp or "").strip(), kind)):
        return "ok"
    setattr(user, att_f, attempts + 1)
    return "invalid"
