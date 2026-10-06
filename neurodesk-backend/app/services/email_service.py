"""Outbound email (Gmail SMTP). Credentials come from environment variables —
EMAIL_HOST / EMAIL_PORT / EMAIL_USERNAME / EMAIL_PASSWORD / EMAIL_FROM — and are
never hardcoded. Gmail needs an App Password, not the account password."""
import logging
import smtplib
import ssl
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText

from app.core.config import settings

log = logging.getLogger("neurodesk.email")
_TIMEOUT_SECONDS = 15


def _credentials():
    user = settings.EMAIL_USERNAME or settings.SMTP_USER
    password = settings.EMAIL_PASSWORD or settings.SMTP_PASSWORD
    sender = settings.EMAIL_FROM or user
    return user, password, sender


def send_verification_email(to_email: str, otp: str) -> bool:
    """Returns True if the SMTP server accepted the message, False otherwise.
    Never raises: the caller reports `email_sent` so the user can hit resend."""
    user, password, sender = _credentials()
    if not user or not password:
        log.error("Email not configured (EMAIL_USERNAME / EMAIL_PASSWORD missing); OTP not sent to %s", to_email)
        return False

    minutes = settings.OTP_EXPIRE_MINUTES
    text = (
        f"Your NeuroDesk AI verification code is: {otp}\n\n"
        f"This code expires in {minutes} minutes. If you didn't create an account, ignore this email."
    )
    html = f"""\
<div style="font-family:Arial,sans-serif;max-width:480px;margin:auto;padding:32px;background:#ffffff;border-radius:12px;border:1px solid #e5e7eb">
  <h2 style="margin:0 0 8px;color:#111827">NeuroDesk AI</h2>
  <p style="color:#374151">Use this code to verify your email address:</p>
  <p style="font-size:34px;letter-spacing:8px;font-weight:bold;color:#2563eb;margin:16px 0">{otp}</p>
  <p style="color:#6b7280;font-size:13px">This code expires in {minutes} minutes. If you didn't create an account, you can ignore this email.</p>
</div>"""

    msg = MIMEMultipart("alternative")
    msg["Subject"] = "NeuroDesk AI - Your verification code"
    msg["From"] = f"NeuroDesk AI <{sender}>"
    msg["To"] = to_email
    msg.attach(MIMEText(text, "plain"))
    msg.attach(MIMEText(html, "html"))

    try:
        if settings.EMAIL_PORT == 465:
            with smtplib.SMTP_SSL(settings.EMAIL_HOST, 465, timeout=_TIMEOUT_SECONDS,
                                  context=ssl.create_default_context()) as server:
                server.login(user, password)
                server.send_message(msg)
        else:
            with smtplib.SMTP(settings.EMAIL_HOST, settings.EMAIL_PORT, timeout=_TIMEOUT_SECONDS) as server:
                server.starttls(context=ssl.create_default_context())
                server.login(user, password)
                server.send_message(msg)
        return True
    except Exception as exc:  # smtplib raises many types; all mean "not sent"
        log.error("Failed to send verification email to %s: %s: %s", to_email, type(exc).__name__, exc)
        return False
