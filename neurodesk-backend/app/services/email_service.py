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


def _brevo_key() -> str:
    # Tolerate a key pasted with spaces, a newline or surrounding quotes.
    return (settings.BREVO_API_KEY or "").strip().strip("\"'").strip()


def _send_via_brevo(
    to_email: str,
    subject: str,
    text: str,
    html: str,
    sender: str,
    sender_name: str = "NeuroDesk Ai",
    reply_to: str = "",
) -> bool:
    """Brevo transactional email over HTTPS (port 443), so it works where SMTP is blocked."""
    payload = {
        "sender": {"name": sender_name, "email": sender},
        "to": [{"email": to_email}],
        "subject": subject,
        "textContent": text,
        "htmlContent": html,
    }
    if reply_to:
        payload["replyTo"] = {"email": reply_to}
    body = json.dumps(payload).encode()
    req = urllib.request.Request(
        "https://api.brevo.com/v3/smtp/email",
        data=body,
        headers={"api-key": _brevo_key(), "content-type": "application/json", "accept": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=_TIMEOUT_SECONDS) as resp:
            return 200 <= resp.status < 300
    except urllib.error.HTTPError as exc:
        # 401 = bad API key, 400 = sender address not verified in Brevo, etc.
        body = exc.read()[:400]
        log.error("Brevo rejected the email to %s: HTTP %s %s", to_email, exc.code, body)
        if exc.code == 401 and b"unrecognised IP" in body:
            log.error(
                "Brevo 401 hint: the key is fine, but Brevo is blocking this server's IP. In Brevo open "
                "Security > Authorised IPs and DEACTIVATE blocking (Render's IPs change, so they can't be listed)."
            )
        elif exc.code == 401:
            key = _brevo_key()
            hint = (
                "This looks like an SMTP key (xsmtpsib-...). Create an API key instead: Brevo > SMTP & API > API Keys."
                if key.startswith("xsmtpsib-")
                else "The key is not valid. Create a new API key in Brevo (SMTP & API > API Keys, starts with xkeysib-) and update BREVO_API_KEY."
            )
            log.error("Brevo 401 hint: %s (key starts with %r, length %d)", hint, key[:9], len(key))
    except Exception as exc:
        log.error("Brevo request failed for %s: %s: %s", to_email, type(exc).__name__, exc)
    return False


def send_verification_email(to_email: str, otp: str, purpose: str = "verify") -> bool:
    """Returns True if the provider accepted the message, False otherwise. Never raises.
    Run it in a background task: a slow or blocked mail server must not delay the API reply."""
    user, password, sender = _credentials()
    if not settings.BREVO_API_KEY and (not user or not password):
        log.error(
            "Email not configured (set BREVO_API_KEY, or EMAIL_USERNAME + EMAIL_PASSWORD); OTP not sent to %s", to_email
        )
        return False

    minutes = settings.OTP_EXPIRE_MINUTES
    if purpose == "reset":
        subject = "NeuroDesk Ai - Reset your password"
        intro = "Use this code to reset your password:"
        ignore = "If you didn't ask to reset your password, you can ignore this email; your password will not change."
    else:
        subject = "NeuroDesk Ai - Your verification code"
        intro = "Use this code to verify your email address:"
        ignore = "If you didn't create an account, you can ignore this email."
    text = f"{intro} {otp}\n\nThis code expires in {minutes} minutes. {ignore}"
    html = f"""\
<div style="font-family:Arial,sans-serif;max-width:480px;margin:auto;padding:32px;background:#ffffff;border-radius:12px;border:1px solid #e5e7eb">
  <h2 style="margin:0 0 8px;color:#111827">NeuroDesk Ai</h2>
  <p style="color:#374151">{intro}</p>
  <p style="font-size:34px;letter-spacing:8px;font-weight:bold;color:#2563eb;margin:16px 0">{otp}</p>
  <p style="color:#6b7280;font-size:13px">This code expires in {minutes} minutes. {ignore}</p>
</div>"""

    if settings.BREVO_API_KEY:
        return _send_via_brevo(to_email, subject, text, html, sender or user or "")

    msg = MIMEMultipart("alternative")
    msg["Subject"] = subject
    msg["From"] = f"NeuroDesk Ai <{sender}>"
    msg["To"] = to_email
    msg.attach(MIMEText(text, "plain"))
    msg.attach(MIMEText(html, "html"))

    try:
        if settings.EMAIL_PORT == 465:
            with smtplib.SMTP_SSL(
                settings.EMAIL_HOST, 465, timeout=_TIMEOUT_SECONDS, context=ssl.create_default_context()
            ) as server:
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


def send_user_email(to_email: str, subject: str, body: str, from_name: str, reply_to: str) -> bool:
    """Sends a message a signed-in user wrote, from NeuroDesk's sending address. It shows as
    "<name> via NeuroDesk" and replies go to the user's own address. Returns True if accepted."""
    import html as _html

    user, password, sender = _credentials()
    footer = f"Sent with NeuroDesk Ai on behalf of {from_name} ({reply_to}). Reply to this email to answer them."
    text = f"{body}\n\n--\n{footer}"
    html_body = "<br>".join(_html.escape(body).splitlines())
    html_doc = (
        f'<div style="font-family:Arial,sans-serif;font-size:15px;color:#111827">{html_body}</div>'
        f'<p style="color:#9ca3af;font-size:12px;margin-top:24px">{_html.escape(footer)}</p>'
    )
    name = f"{from_name} via NeuroDesk"[:70]
    if settings.BREVO_API_KEY:
        return _send_via_brevo(
            to_email, subject or "(no subject)", text, html_doc, sender or user or "", name, reply_to
        )
    if not user or not password:
        log.error("Email not configured; user message to %s not sent", to_email)
        return False
    msg = MIMEMultipart("alternative")
    msg["Subject"] = subject or "(no subject)"
    msg["From"] = f"{name} <{sender}>"
    msg["To"] = to_email
    msg["Reply-To"] = reply_to
    msg.attach(MIMEText(text, "plain"))
    msg.attach(MIMEText(html_doc, "html"))
    try:
        if settings.EMAIL_PORT == 465:
            with smtplib.SMTP_SSL(
                settings.EMAIL_HOST, 465, timeout=_TIMEOUT_SECONDS, context=ssl.create_default_context()
            ) as server:
                server.login(user, password)
                server.send_message(msg)
        else:
            with smtplib.SMTP(settings.EMAIL_HOST, settings.EMAIL_PORT, timeout=_TIMEOUT_SECONDS) as server:
                server.starttls(context=ssl.create_default_context())
                server.login(user, password)
                server.send_message(msg)
        return True
    except Exception as exc:
        log.error("Failed to send a user's email to %s: %s: %s", to_email, type(exc).__name__, exc)
        return False
