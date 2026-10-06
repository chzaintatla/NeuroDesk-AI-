"""Outbound email (Gmail SMTP). Credentials come from environment variables —
EMAIL_HOST / EMAIL_PORT / EMAIL_USERNAME / EMAIL_PASSWORD / EMAIL_FROM — and are
never hardcoded. Gmail needs an App Password, not the account password."""
import json
import logging
import smtplib
import ssl
import urllib.error
import urllib.request
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText

from app.core.config import settings

log = logging.getLogger("neurodesk.email")
_TIMEOUT_SECONDS = 8


def _credentials():
    user = settings.EMAIL_USERNAME or settings.SMTP_USER
    password = settings.EMAIL_PASSWORD or settings.SMTP_PASSWORD
    sender = settings.EMAIL_FROM or user
    return user, password, sender


def _send_via_brevo(to_email: str, subject: str, text: str, html: str, sender: str) -> bool:
    """Brevo transactional email over HTTPS (port 443), so it works where SMTP is blocked."""
    body = json.dumps({
        "sender": {"name": "NeuroDesk AI", "email": sender},
        "to": [{"email": to_email}],
        "subject": subject,
        "textContent": text,
        "htmlContent": html,
    }).encode()
    req = urllib.request.Request(
        "https://api.brevo.com/v3/smtp/email",
        data=body,
        headers={"api-key": settings.BREVO_API_KEY, "content-type": "application/json", "accept": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=_TIMEOUT_SECONDS) as resp:
            return 200 <= resp.status < 300
    except urllib.error.HTTPError as exc:
        # 401 = bad API key, 400 = sender address not verified in Brevo, etc.
        log.error("Brevo rejected the email to %s: HTTP %s %s", to_email, exc.code, exc.read()[:300])
    except Exception as exc:
        log.error("Brevo request failed for %s: %s: %s", to_email, type(exc).__name__, exc)
    return False


def send_verification_email(to_email: str, otp: str) -> bool:
    """Returns True if the provider accepted the message, False otherwise. Never raises.
    Run it in a background task: a slow or blocked mail server must not delay the API reply."""
    user, password, sender = _credentials()
    if not settings.BREVO_API_KEY and (not user or not password):
        log.error("Email not configured (set BREVO_API_KEY, or EMAIL_USERNAME + EMAIL_PASSWORD); OTP not sent to %s", to_email)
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

    if settings.BREVO_API_KEY:
        return _send_via_brevo(to_email, "NeuroDesk AI - Your verification code", text, html, sender or user or "")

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
