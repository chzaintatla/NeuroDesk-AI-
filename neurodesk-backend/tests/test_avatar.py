"""Profile picture: upload (JPEG/PNG only, size-limited), a reference on the user, replace, remove."""

import os

from app.api import avatar

JPEG = b"\xff\xd8\xff\xe0" + b"0" * 200
PNG = b"\x89PNG\r\n\x1a\n" + b"0" * 200


def _up(client, auth, data, name="a.jpg"):
    return client.post("/auth/avatar", files={"file": (name, data, "image/jpeg")}, headers=auth)


def test_upload_replace_remove(client, auth, tmp_path, monkeypatch):
    monkeypatch.setattr(avatar, "AVATAR_DIR", tmp_path)
    first = _up(client, auth, JPEG).json()["avatar_url"]
    assert first.startswith("/media/avatars/") and first.endswith(".jpg")
    assert client.get("/auth/profile", headers=auth).json()["avatar_url"] == first
    got = client.get(first)
    assert got.status_code == 200 and got.content == JPEG

    second = _up(client, auth, PNG, "b.png").json()["avatar_url"]
    assert second != first and second.endswith(".png")
    assert client.get(first).status_code == 404  # the replaced file is gone
    assert len(os.listdir(tmp_path)) == 1

    assert client.delete("/auth/avatar", headers=auth).json()["avatar_url"] is None
    assert client.get("/auth/profile", headers=auth).json()["avatar_url"] is None
    assert client.get(second).status_code == 404


def test_rejects_non_images_and_large_files(client, auth, tmp_path, monkeypatch):
    monkeypatch.setattr(avatar, "AVATAR_DIR", tmp_path)
    assert _up(client, auth, b"<script>alert(1)</script>", "x.jpg").status_code == 415
    assert _up(client, auth, b"\xff\xd8\xff" + b"0" * (avatar.MAX_BYTES + 10)).status_code == 413
    assert os.listdir(tmp_path) == []


def test_needs_login_and_safe_names(client, tmp_path, monkeypatch):
    monkeypatch.setattr(avatar, "AVATAR_DIR", tmp_path)
    assert client.post("/auth/avatar", files={"file": ("a.jpg", JPEG, "image/jpeg")}).status_code == 401
    assert client.get("/media/avatars/..%5C..%5Capp%5Cmain.py").status_code == 404
