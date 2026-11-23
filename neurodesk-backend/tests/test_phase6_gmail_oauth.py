"""Phase 6 (optional Google sign-in mode): the Gmail API client, with Google simulated."""

import base64
import email
import json
from datetime import datetime, timedelta

import pytest

from app.core.config import settings
from app.database.models import EmailAccount
from app.services import gmail_service


@pytest.fixture()
def google(monkeypatch):
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_ID", "cid")
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_SECRET", "secret")
    monkeypatch.setattr(gmail_service.time, "sleep", lambda s: None)
    calls = []
    routes = {}

    def fake(method, url, headers=None, body=None):
        calls.append((method, url, body))
        for key, handler in routes.items():
            if key in url:
                return handler(method, url, body)
        return 404, {}

    monkeypatch.setattr(gmail_service, "_http", fake)
    return routes, calls


@pytest.fixture()
def account(db, user):
    a = EmailAccount(
        user_id=user.id,
        email="me@gmail.com",
        refresh_token_enc=gmail_service.encrypt("refresh"),
        access_token_enc=gmail_service.encrypt("access"),
        access_expires_at=datetime.utcnow() + timedelta(minutes=30),
    )
    db.add(a)
    db.commit()
    return a


def test_tokens_are_encrypted_at_rest(account):
    assert "refresh" not in account.refresh_token_enc and gmail_service.decrypt(account.refresh_token_enc) == "refresh"


def test_local_day_boundaries():
    now = datetime(2026, 10, 11, 4, 30)  # 09:30 in UTC+5
    assert gmail_service.day_range("today", 300, now) == (datetime(2026, 10, 10, 19, 0), now)
    assert gmail_service.day_range("yesterday", 300, now) == (
        datetime(2026, 10, 9, 19, 0),
        datetime(2026, 10, 10, 19, 0),
    )
    assert gmail_service.day_range("2026-10-01", -240, now) == (
        datetime(2026, 10, 1, 4, 0),
        datetime(2026, 10, 2, 4, 0),
    )


def test_pagination_reads_every_page_and_reports_partial(google, db, account):
    routes, calls = google
    pages = {None: (["a", "b"], "p2"), "p2": (["c"], None)}

    def listing(method, url, body):
        token = url.split("pageToken=")[1].split("&")[0] if "pageToken=" in url else None
        ids, nxt = pages[token]
        return 200, {"messages": [{"id": i} for i in ids], **({"nextPageToken": nxt} if nxt else {})}

    routes["/messages?"] = listing
    assert gmail_service.list_message_ids(db, account, "x") == (["a", "b", "c"], True)
    assert gmail_service.list_message_ids(db, account, "x", limit=2) == (["a", "b"], False)


def test_rate_limit_is_retried(google, db, account):
    routes, calls = google
    state = {"n": 0}

    def flaky(method, url, body):
        state["n"] += 1
        return (429, {}) if state["n"] < 3 else (200, {"emailAddress": "me@gmail.com"})

    routes["/profile"] = flaky
    assert gmail_service.profile_email("access") == "me@gmail.com" and state["n"] == 3


def test_revoked_access_asks_to_reconnect(google, db, account):
    routes, _ = google
    account.access_expires_at = datetime.utcnow() - timedelta(minutes=1)
    db.commit()
    routes["oauth2.googleapis.com/token"] = lambda m, u, b: (400, {"error": "invalid_grant"})
    with pytest.raises(gmail_service.GmailError) as e:
        gmail_service.access_token(db, account)
    assert e.value.code == "reconnect"


def test_reply_goes_in_thread_and_is_verified(google, db, account):
    routes, calls = google
    routes["/messages/send"] = lambda m, u, b: (200, {"id": "sent1", "threadId": "t1"})
    routes["/messages/sent1"] = lambda m, u, b: (200, {"labelIds": ["SENT"]})
    original = {
        "from": "Ali <ali@x.com>",
        "reply_to": "",
        "subject": "Plan",
        "thread_id": "t1",
        "message_id_header": "<abc@x.com>",
        "references": "",
    }
    sent = gmail_service.send_reply(db, account, original, "Sounds good")
    assert sent["verified"] is True and sent["thread_id"] == "t1"
    body = json.loads(next(b for m, u, b in calls if "/messages/send" in u))
    assert body["threadId"] == "t1"
    mime = email.message_from_bytes(base64.urlsafe_b64decode(body["raw"]))
    assert mime["In-Reply-To"] == "<abc@x.com>" and mime["Subject"] == "Re: Plan" and mime["To"] == "Ali <ali@x.com>"


def test_status_says_when_not_configured(client, auth, monkeypatch):
    monkeypatch.setattr(gmail_service.settings, "GOOGLE_CLIENT_ID", "")
    monkeypatch.setattr(gmail_service.settings, "GOOGLE_CLIENT_SECRET", "")
    assert client.get("/gmail/status", headers=auth).json()["configured"] is False
    assert client.get("/gmail/connect", headers=auth).status_code == 503


def test_oauth_state_is_not_a_login_token(client, google):
    from app.core.security import create_access_token

    state = create_access_token({"gmail_state": 1})
    assert client.get("/conversations", headers={"Authorization": f"Bearer {state}"}).status_code == 401


def test_http_refuses_non_https_urls():
    with pytest.raises(gmail_service.GmailError):
        gmail_service._http("GET", "file:///etc/passwd")
    with pytest.raises(gmail_service.GmailError):
        gmail_service._http("GET", "http://127.0.0.1/internal")
