"""One-time email verification codes: random, hashed at rest, expiring,
attempt-limited, and rate-limited for resend."""
import hashlib
import math
import hmac
import secrets
from datetime import datetime, timedelta

from app.core.config import settings


def generate_otp() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"  # CSPRNG, keeps leading zeros


def hash_otp(email: str, otp: str) -> str:
    # Keyed with SECRET_KEY and bound to the email, so a leaked DB row can't be
    # brute-forced offline without the key, or reused across accounts.
    return hmac.new(settings.SECRET_KEY.encode(), f"{email.lower()}:{otp}".encode(), hashlib.sha256).hexdigest()


def issue_otp(user) -> str:
    """Create a fresh code on `user` (caller commits) and return the plaintext to email."""
    otp = generate_otp()
    now = datetime.utcnow()
    user.otp_code = hash_otp(user.email, otp)
    user.otp_expires_at = now + timedelta(minutes=settings.OTP_EXPIRE_MINUTES)
    user.otp_sent_at = now
    user.otp_attempts = 0
    return otp


def seconds_until_resend(user) -> int:
    if not user.otp_sent_at:
        return 0
    wait = timedelta(seconds=settings.OTP_RESEND_COOLDOWN_SECONDS) - (datetime.utcnow() - user.otp_sent_at)
    return max(0, math.ceil(wait.total_seconds()))


def check_otp(user, otp: str) -> str:
    """Returns 'ok', 'expired', 'locked' or 'invalid'. Counts failed attempts on `user`."""
    if not user.otp_code or not user.otp_expires_at:
        return "expired"
    if datetime.utcnow() > user.otp_expires_at:
        return "expired"
    if (user.otp_attempts or 0) >= settings.OTP_MAX_ATTEMPTS:
        return "locked"
    if hmac.compare_digest(user.otp_code, hash_otp(user.email, (otp or "").strip())):
        return "ok"
    user.otp_attempts = (user.otp_attempts or 0) + 1
    return "invalid"
