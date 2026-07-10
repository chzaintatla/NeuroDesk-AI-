import smtplib
import os
from email.mime.text import MIMEText
from email.mime.multipart import MIMEMultipart


def send_email(to: str, subject: str, body: str, from_email: str = None, password: str = None) -> dict:
    from_email = from_email or os.environ.get("EMAIL_ADDRESS")
    password = password or os.environ.get("EMAIL_PASSWORD")
    smtp_host = os.environ.get("SMTP_HOST", "smtp.gmail.com")
    smtp_port = int(os.environ.get("SMTP_PORT", "587"))

    if not from_email or not password:
        return {"error": "EMAIL_ADDRESS and EMAIL_PASSWORD env vars required for email sending"}

    try:
        msg = MIMEMultipart()
        msg["From"] = from_email
        msg["To"] = to
        msg["Subject"] = subject
        msg.attach(MIMEText(body, "plain"))

        with smtplib.SMTP(smtp_host, smtp_port) as server:
            server.starttls()
            server.login(from_email, password)
            server.sendmail(from_email, to, msg.as_string())

        return {"status": "success", "sent_to": to, "subject": subject}
    except Exception as e:
        return {"error": str(e)}


def open_email_client() -> dict:
    import subprocess
    result = subprocess.run(["powershell", "-Command", 'Start-Process "outlook.exe"'],
                            capture_output=True, text=True)
    return {"status": "success" if result.returncode == 0 else "error", "output": result.stdout}


def summarize_recent(count: int = 5) -> dict:
    return {
        "note": "Email reading requires IMAP credentials. Set IMAP_HOST, EMAIL_ADDRESS, EMAIL_PASSWORD env vars.",
        "count_requested": count
    }
