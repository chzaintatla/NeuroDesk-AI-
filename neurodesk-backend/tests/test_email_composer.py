"""Unified email composer: one draft workflow for new mail, replies and forwards, with Google simulated."""

import base64
import email as email_lib
import json
import uuid
from datetime import datetime, timedelta

import pytest

from app.core.config import settings
from app.core.security import create_access_token, hash_password
from app.database.models import EmailAccount, EmailSendRecord, User
from app.services import gmail_service

SCOPES = "https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/gmail.send openid email"


@pytest.fixture()
def google(monkeypatch):
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_ID", "cid")
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_SECRET", "secret")
    monkeypatch.setattr(gmail_service.time, "sleep", lambda s: None)
    calls, routes = [], {}

    def fake(method, url, headers=None, body=None):
        calls.append((method, url, body))
        for key, handler in routes.items():
            if key in url:
                return handler(method, url, body)
        return 404, {}

    monkeypatch.setattr(gmail_service, "_http", fake)
    routes["/messages/send"] = lambda m, u, b: (200, {"id": "sent1", "threadId": "t1"})
    routes["/messages/sent1"] = lambda m, u, b: (200, {"labelIds": ["SENT"]})
    return routes, calls


def make_account(db, user, email="me@gmail.com", scopes=SCOPES):
    a = EmailAccount(
        user_id=user.id,
        email=email,
        refresh_token_enc=gmail_service.encrypt("refresh"),
        access_token_enc=gmail_service.encrypt("access"),
        access_expires_at=datetime.utcnow() + timedelta(minutes=30),
        scopes=scopes,
    )
    db.add(a)
    db.commit()
    return a


@pytest.fixture()
def account(db, user):
    return make_account(db, user)


def draft(client, auth, account, **kw):
    body = {
        "email_account_id": account.id,
        "to": ["ali@example.com"],
        "subject": "Project done",
        "body": "Hello Ali, finished.",
        **kw,
    }
    r = client.post("/email/drafts", json=body, headers=auth)
    assert r.status_code == 200, r.text
    return r.json()


def sent_mime(calls):
    raw = json.loads([c for c in calls if c[1].endswith("/messages/send")][-1][2])["raw"]
    return email_lib.message_from_bytes(base64.urlsafe_b64decode(raw))


def test_from_is_always_the_connected_account_even_if_the_client_sends_another(client, auth, account, google):
    d = draft(client, auth, account, **{"from": "boss@evil.com"})
    assert d["from"] == "me@gmail.com"
    r = client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    assert (
        r.status_code == 200
        and r.json()["record"]["verified"] is True
        and r.json()["record"]["provider_message_id"] == "sent1"
    )
    assert sent_mime(google[1])["From"] == "me@gmail.com"


def test_nothing_is_sent_without_approval_or_for_a_stale_version(client, auth, account, google):
    d = draft(client, auth, account)
    assert (
        client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"]}, headers=auth).json()["detail"][
            "code"
        ]
        == "APPROVAL_REQUIRED"
    )
    edited = client.patch(f"/email/drafts/{d['id']}", json={"subject": "Changed"}, headers=auth).json()
    assert edited["version"] == d["version"] + 1
    stale = client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    assert stale.status_code == 409 and stale.json()["detail"]["code"] == "DRAFT_CHANGED"
    assert not [c for c in google[1] if c[1].endswith("/messages/send")]


def test_cc_bcc_and_address_validation(client, auth, account, google):
    bad = client.post("/email/drafts", json={"email_account_id": account.id, "to": ["not-an-address"]}, headers=auth)
    assert bad.status_code == 400 and bad.json()["detail"]["code"] == "INVALID_RECIPIENT"
    inj = client.post(
        "/email/drafts", json={"email_account_id": account.id, "to": ["a@x.com\nBcc: spy@x.com"]}, headers=auth
    )
    assert inj.status_code == 400
    d = draft(client, auth, account, cc=["Boss <boss@example.com>"], bcc="hidden@example.com")
    client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    m = sent_mime(google[1])
    assert m["Cc"] == "boss@example.com" and m["Bcc"] == "hidden@example.com" and m["To"] == "ali@example.com"


def test_the_same_draft_version_is_never_sent_twice(client, auth, account, google):
    d = draft(client, auth, account)
    url, body = f"/email/drafts/{d['id']}/send", {"version": d["version"], "approve": True}
    assert client.post(url, json=body, headers=auth).json()["duplicate"] is False
    again = client.post(url, json=body, headers=auth)
    assert again.status_code == 200 and again.json()["duplicate"] is True
    assert len([c for c in google[1] if c[1].endswith("/messages/send")]) == 1


def test_an_unclear_result_is_recorded_and_not_retried(client, auth, account, google, db):
    def boom(m, u, b):
        raise TimeoutError("connection dropped")

    google[0]["/messages/send"] = boom
    d = draft(client, auth, account)
    url, body = f"/email/drafts/{d['id']}/send", {"version": d["version"], "approve": True}
    r = client.post(url, json=body, headers=auth)
    assert (
        r.status_code == 502
        and r.json()["detail"]["code"] == "SEND_RESULT_UNKNOWN"
        and r.json()["detail"]["retry_safe"] is False
    )
    google[0]["/messages/send"] = lambda m, u, b: (200, {"id": "sent1", "threadId": "t1"})
    again = client.post(url, json=body, headers=auth)
    assert again.status_code == 409 and again.json()["detail"]["code"] == "SEND_RESULT_UNKNOWN"
    assert db.query(EmailSendRecord).filter_by(draft_id=d["id"]).one().send_status == "unknown"


def test_a_provider_rejection_is_a_clean_failure_that_can_be_fixed(client, auth, account, google):
    google[0]["/messages/send"] = lambda m, u, b: (400, {"error": {"message": "Invalid To header"}})
    d = draft(client, auth, account)
    r = client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    assert (
        r.status_code == 502
        and r.json()["detail"]["code"] == "SEND_REJECTED"
        and "access" not in r.text.lower().replace("accepts", "")
    )
    google[0]["/messages/send"] = lambda m, u, b: (200, {"id": "sent1", "threadId": "t1"})
    fixed = client.patch(f"/email/drafts/{d['id']}", json={"to": ["ali@example.com"]}, headers=auth).json()
    assert (
        client.post(
            f"/email/drafts/{d['id']}/send", json={"version": fixed["version"], "approve": True}, headers=auth
        ).status_code
        == 200
    )


def test_expired_authorization_asks_to_reconnect(client, auth, account, google, db):
    account.access_expires_at = datetime.utcnow() - timedelta(minutes=1)
    db.commit()
    google[0]["oauth2.googleapis.com/token"] = lambda m, u, b: (400, {"error": "invalid_grant"})
    d = draft(client, auth, account)
    r = client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    assert r.status_code == 401 and r.json()["detail"]["code"] == "EMAIL_ACCOUNT_UNAUTHORIZED"


def test_an_account_connected_without_send_permission_cannot_send(client, auth, db, user, google):
    ro = make_account(db, user, "ro@gmail.com", scopes="https://www.googleapis.com/auth/gmail.readonly")
    d = draft(client, auth, ro)
    r = client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    assert r.status_code == 401 and "send" in r.json()["detail"]["message"]


def test_another_users_account_and_drafts_are_invisible(client, auth, account, db, google):
    other = User(
        name="Other",
        email=f"o_{uuid.uuid4().hex[:6]}@example.com",
        password=hash_password("Password@123"),
        is_verified=1,
    )
    db.add(other)
    db.commit()
    oauth = {"Authorization": "Bearer " + create_access_token({"sub": other.email})}
    assert (
        client.post(
            "/email/drafts", json={"email_account_id": account.id, "to": ["a@x.com"]}, headers=oauth
        ).status_code
        == 404
    )
    d = draft(client, auth, account)
    assert client.get(f"/email/drafts/{d['id']}", headers=oauth).status_code == 404
    assert (
        client.post(f"/email/drafts/{d['id']}/send", json={"version": 1, "approve": True}, headers=oauth).status_code
        == 404
    )
    assert client.get("/email/send-records", headers=oauth).json() == []


def test_reading_and_sending_use_the_same_selected_account(client, auth, account, db, user, google):
    second = make_account(db, user, "work@example.com")
    d = draft(client, auth, second)
    assert d["email_account_id"] == second.id and d["from"] == "work@example.com"
    moved = client.patch(f"/email/drafts/{d['id']}", json={"email_account_id": account.id}, headers=auth).json()
    assert moved["from"] == "me@gmail.com"  # switching the account re-derives From; it is never left stale
    missing = client.post("/email/drafts", json={"to": ["a@x.com"]}, headers=auth)
    assert missing.status_code == 422  # no silent default account


def test_reply_keeps_the_thread_and_shows_the_recipient_for_review(client, auth, account, google):
    orig = {
        "id": "m1",
        "threadId": "t9",
        "labelIds": ["INBOX"],
        "snippet": "hi",
        "payload": {
            "headers": [
                {"name": "From", "value": "Ali <ali@example.com>"},
                {"name": "Subject", "value": "Meeting"},
                {"name": "Message-ID", "value": "<abc@x>"},
                {"name": "Date", "value": "Mon, 23 Nov 2026 10:00:00 +0000"},
            ],
            "mimeType": "text/plain",
            "body": {},
        },
    }
    google[0]["/messages/m1"] = lambda m, u, b: (200, orig)
    r = client.post(
        "/email/messages/m1/reply", json={"email_account_id": account.id, "body": "I will attend."}, headers=auth
    )
    d = r.json()
    assert (
        d["kind"] == "reply"
        and d["to"] == ["ali@example.com"]
        and d["subject"] == "Re: Meeting"
        and d["thread_id"] == "t9"
    )
    client.post(f"/email/drafts/{d['id']}/send", json={"version": d["version"], "approve": True}, headers=auth)
    m = sent_mime(google[1])
    assert (
        m["In-Reply-To"] == "<abc@x>"
        and json.loads([c for c in google[1] if c[1].endswith("/messages/send")][-1][2])["threadId"] == "t9"
    )


def test_forward_quotes_the_original_and_needs_an_explicit_recipient(client, auth, account, google):
    orig = {
        "id": "m2",
        "threadId": "t2",
        "labelIds": [],
        "snippet": "s",
        "payload": {
            "headers": [
                {"name": "From", "value": "ceo@example.com"},
                {"name": "Subject", "value": "Plan"},
                {"name": "To", "value": "me@gmail.com"},
            ],
            "mimeType": "text/plain",
            "body": {"data": base64.urlsafe_b64encode(b"Secret plan text").decode()},
        },
    }
    google[0]["/messages/m2"] = lambda m, u, b: (200, orig)
    r = client.post(
        "/email/messages/m2/forward",
        json={"email_account_id": account.id, "to": "ali@example.com", "note": "FYI"},
        headers=auth,
    ).json()
    assert (
        r["kind"] == "forward"
        and r["subject"] == "Fwd: Plan"
        and "Secret plan text" in r["body"]
        and r["to"] == ["ali@example.com"]
    )


def test_attachments_must_be_the_users_own_files(client, auth, account, google, db, user):
    bad = client.post(
        "/email/drafts",
        json={"email_account_id": account.id, "to": ["a@x.com"], "attachment_ids": ["not-mine"]},
        headers=auth,
    )
    assert bad.status_code == 404 and bad.json()["detail"]["code"] == "ATTACHMENT_UNAVAILABLE"


def test_legacy_send_endpoint_no_longer_claims_it_sent(client, auth, account, google):
    r = client.post(
        "/email/send",
        json={"to_email": "a@x.com", "subject": "s", "body": "b", "email_account_id": account.id},
        headers=auth,
    ).json()
    assert (
        r["status"] == "draft" and r["sent"] is False and not [c for c in google[1] if c[1].endswith("/messages/send")]
    )


def _msg(mid, subject="Hello", unread=True):
    return {
        "id": mid,
        "threadId": "t" + mid,
        "labelIds": ["INBOX"] + (["UNREAD"] if unread else []),
        "snippet": "snip",
        "payload": {
            "headers": [
                {"name": "From", "value": "Ali <ali@example.com>"},
                {"name": "Subject", "value": subject},
                {"name": "To", "value": "me@gmail.com"},
                {"name": "Date", "value": "Mon, 23 Nov 2026 10:00:00 +0000"},
            ],
            "mimeType": "text/plain",
            "body": {"data": base64.urlsafe_b64encode(b"Full secret body").decode()},
        },
    }


def test_inbox_list_has_no_bodies_and_read_has_the_text(client, auth, account, google):
    google[0]["/messages?"] = lambda m, u, b: (200, {"messages": [{"id": "a"}, {"id": "b"}], "nextPageToken": "n2"})
    google[0]["/messages/a"] = lambda m, u, b: (200, _msg("a", "First"))
    google[0]["/messages/b"] = lambda m, u, b: (200, _msg("b", "Second", unread=False))
    r = client.get(f"/email/accounts/{account.id}/messages?label=INBOX", headers=auth).json()
    assert (
        [m["subject"] for m in r["messages"]] == ["First", "Second"]
        and r["next_page_token"] == "n2"
        and r["from"] == "me@gmail.com"
    )
    assert "body" not in r["messages"][0] and r["messages"][0]["unread"] is True and r["messages"][1]["unread"] is False
    assert "labelIds=INBOX" in [c for c in google[1] if "/messages?" in c[1]][0][1]
    google[0]["/messages/a"] = lambda m, u, b: (200, _msg("a", "First"))
    one = client.get(f"/email/accounts/{account.id}/messages/a", headers=auth).json()
    assert one["body"] == "Full secret body" and one["subject"] == "First"


def test_inbox_is_per_user_and_reports_reconnect(client, auth, account, google, db):
    import uuid

    o = User(
        name="O", email=f"o_{uuid.uuid4().hex[:6]}@example.com", password=hash_password("Password@123"), is_verified=1
    )
    db.add(o)
    db.commit()
    h = {"Authorization": "Bearer " + create_access_token({"sub": o.email})}
    assert client.get(f"/email/accounts/{account.id}/messages", headers=h).status_code == 404
    account.access_expires_at = datetime.utcnow() - timedelta(minutes=1)
    db.commit()
    google[0]["oauth2.googleapis.com/token"] = lambda m, u, b: (400, {"error": "invalid_grant"})
    r = client.get(f"/email/accounts/{account.id}/messages", headers=auth)
    assert r.status_code == 401 and r.json()["detail"]["code"] == "EMAIL_ACCOUNT_UNAUTHORIZED"
