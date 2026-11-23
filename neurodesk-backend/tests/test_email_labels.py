"""Folder / label summaries: the label filter, the label list, and the chat wording."""

from datetime import datetime, timedelta

import pytest

from app.core.config import settings
from app.database.models import EmailAccount
from app.services import email_digest as dg, email_digest_parser as parser, gmail_service


def test_label_becomes_a_gmail_label_search():
    q = dg.build_query(datetime(2026, 11, 1), datetime(2026, 11, 2), {"label": "Project X"})
    assert "label:project-x" in q
    assert "label:" not in dg.build_query(datetime(2026, 11, 1), datetime(2026, 11, 2), {})
    inj = dg.build_query(datetime(2026, 11, 1), datetime(2026, 11, 2), {"label": 'x" OR in:anywhere'})
    assert '"' not in inj.split("label:")[1].split(" ")[0]


def test_chat_wording_finds_the_label():
    p = parser.parse("summarize yesterday's emails in the Clients label")
    assert p["filters"]["label"] == "Clients"
    p = parser.parse("summarize today's emails in my Work folder")
    assert p["filters"]["label"].lower().endswith("work")


@pytest.fixture()
def account(db, user, monkeypatch):
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_ID", "cid")
    monkeypatch.setattr(settings, "GOOGLE_CLIENT_SECRET", "secret")
    a = EmailAccount(
        user_id=user.id,
        email="me@gmail.com",
        refresh_token_enc=gmail_service.encrypt("r"),
        access_token_enc=gmail_service.encrypt("a"),
        access_expires_at=datetime.utcnow() + timedelta(minutes=30),
        scopes="gmail.readonly",
    )
    db.add(a)
    db.commit()
    return a


def test_labels_endpoint_lists_system_folders_then_user_labels(client, auth, account, monkeypatch):
    monkeypatch.setattr(
        gmail_service,
        "_http",
        lambda m, u, h=None, b=None: (
            200,
            {
                "labels": [
                    {"id": "INBOX", "name": "INBOX", "type": "system"},
                    {"id": "CHAT", "name": "CHAT", "type": "system"},
                    {"id": "Label_1", "name": "Clients", "type": "user"},
                    {"id": "SPAM", "name": "SPAM", "type": "system"},
                ]
            },
        ),
    )
    r = client.get(f"/email/accounts/{account.id}/labels", headers=auth)
    assert r.status_code == 200
    names = [x["name"] for x in r.json()["labels"]]
    assert names == ["Inbox", "Spam", "Clients"]  # CHAT is not a folder worth summarising


def test_labels_of_someone_elses_account_are_404(client, auth, account, db):
    import uuid
    from app.core.security import create_access_token, hash_password
    from app.database.models import User

    o = User(
        name="O", email=f"o_{uuid.uuid4().hex[:6]}@example.com", password=hash_password("Password@123"), is_verified=1
    )
    db.add(o)
    db.commit()
    h = {"Authorization": "Bearer " + create_access_token({"sub": o.email})}
    assert client.get(f"/email/accounts/{account.id}/labels", headers=h).status_code == 404
