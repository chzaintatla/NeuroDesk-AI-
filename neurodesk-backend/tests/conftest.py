"""Test setup: a throwaway SQLite database and no AI key, so every test runs offline and deterministically.

Environment variables win over .env in pydantic-settings, so they must be set before `app` is imported.
"""

import os
import tempfile
import uuid

_DB = os.path.join(tempfile.mkdtemp(prefix="neurodesk_test_"), "test.db")
os.environ["DATABASE_URL"] = f"sqlite:///{_DB}"
os.environ["SECRET_KEY"] = "test-secret"
os.environ["GROQ_API_KEY"] = ""
os.environ["OPENAI_API_KEY"] = ""

import pytest
from fastapi.testclient import TestClient

from app.main import app
from app.core.security import create_access_token, hash_password
from app.database.db import SessionLocal
from app.database.models import User, Device
from app.services import device_state_service


@pytest.fixture()
def client():
    with TestClient(app) as c:
        yield c


@pytest.fixture()
def db():
    s = SessionLocal()
    try:
        yield s
    finally:
        s.close()


@pytest.fixture()
def user(db):
    u = User(
        name="Tester",
        email=f"t_{uuid.uuid4().hex[:8]}@example.com",
        password=hash_password("Password@123"),
        is_verified=1,
    )
    db.add(u)
    db.commit()
    db.refresh(u)
    return u


@pytest.fixture()
def token(user):
    return create_access_token({"sub": user.email})


@pytest.fixture()
def auth(token):
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture()
def device(db, user):
    d = Device(user_id=user.id, device_name="DESKTOP-TEST", os="Windows 11", status="online")
    db.add(d)
    db.commit()
    db.refresh(d)
    device_state_service.forget(d.id)
    return d


@pytest.fixture(autouse=True)
def _no_app_list_refresh_on_connect(monkeypatch):
    """A PC connecting would otherwise be sent an app discovery first; tests that count messages don't expect it
    (tests/test_applications.py turns it back on)."""
    from app.services import app_inventory_service

    monkeypatch.setattr(app_inventory_service, "AUTO_REFRESH", False)
