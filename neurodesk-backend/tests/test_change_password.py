"""Changing the password from inside the app: the current password is required, the new one follows the sign-up rules."""

import uuid

from app.api import auth as auth_api
from app.core.security import create_access_token, hash_password, verify_password
from app.database.models import User

OLD, NEW = "Password@123", "Newpass@456"


def _user(db):
    u = User(name="T", email=f"t_{uuid.uuid4().hex[:8]}@example.com", password=hash_password(OLD), is_verified=1)
    db.add(u)
    db.commit()
    return u


def _hdr(u):
    return {"Authorization": f"Bearer {create_access_token({'sub': u.email})}"}


def _post(client, u, current, new):
    return client.post(
        "/auth/change-password", json={"current_password": current, "new_password": new}, headers=_hdr(u)
    )


def test_needs_sign_in(client):
    assert client.post("/auth/change-password", json={"current_password": OLD, "new_password": NEW}).status_code == 401


def test_changes_the_password_when_the_current_one_is_right(client, db):
    auth_api._PASSWORD_TRIES.clear()
    u = _user(db)
    assert _post(client, u, OLD, NEW).status_code == 200
    db.refresh(u)
    assert verify_password(NEW, u.password) and not verify_password(OLD, u.password)


def test_refuses_a_wrong_current_password_a_weak_new_one_and_no_change(client, db):
    auth_api._PASSWORD_TRIES.clear()
    u = _user(db)
    assert _post(client, u, "Wrong@123", NEW).json()["detail"] == "Your current password is not correct."
    assert _post(client, u, OLD, "short").status_code == 400
    assert _post(client, u, OLD, "alllowercase1@").status_code == 400  # no capital letter
    assert _post(client, u, OLD, OLD).json()["detail"] == "The new password must be different from the current one."
    db.refresh(u)
    assert verify_password(OLD, u.password)  # nothing changed


def test_guessing_the_current_password_is_limited(client, db):
    auth_api._PASSWORD_TRIES.clear()
    u = _user(db)
    for _ in range(auth_api._PASSWORD_TRIES_MAX):
        assert _post(client, u, "Wrong@123", NEW).status_code == 400
    assert _post(client, u, "Wrong@123", NEW).status_code == 429
    assert _post(client, u, OLD, NEW).status_code == 429  # even the right one waits
