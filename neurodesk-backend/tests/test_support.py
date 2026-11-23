"""Help & Support messages: bug reports with a screenshot, feedback with stars, delete-account requests."""

import json

from app.api import support

PNG = b"\x89PNG\r\n\x1a\n" + b"0" * 100


def _lines(path):
    return [json.loads(l) for l in (path / "messages.jsonl").read_text(encoding="utf-8").splitlines()]


def test_bug_with_screenshot_and_feedback(client, auth, tmp_path, monkeypatch):
    monkeypatch.setattr(support, "SUPPORT_DIR", tmp_path)
    r = client.post(
        "/support/messages",
        data={"kind": "bug", "message": "Scan QR freezes"},
        files={"screenshot": ("s.png", PNG, "image/png")},
        headers=auth,
    )
    assert r.status_code == 201
    ref = r.json()["ref"]
    assert (tmp_path / f"{ref}.png").read_bytes() == PNG
    assert (
        client.post(
            "/support/messages", data={"kind": "feedback", "message": "", "rating": "5"}, headers=auth
        ).status_code
        == 201
    )
    assert client.post("/support/messages", data={"kind": "delete_account"}, headers=auth).status_code == 201
    rows = _lines(tmp_path)
    assert [r["kind"] for r in rows] == ["bug", "feedback", "delete_account"]
    assert rows[0]["screenshot"] == f"{ref}.png" and rows[1]["rating"] == 5


def test_rejects_bad_input(client, auth, tmp_path, monkeypatch):
    monkeypatch.setattr(support, "SUPPORT_DIR", tmp_path)
    assert client.post("/support/messages", data={"kind": "spam", "message": "x"}, headers=auth).status_code == 400
    assert client.post("/support/messages", data={"kind": "feedback", "rating": "9"}, headers=auth).status_code == 400
    assert client.post("/support/messages", data={"kind": "bug", "message": "  "}, headers=auth).status_code == 400
    assert (
        client.post(
            "/support/messages",
            data={"kind": "bug", "message": "x"},
            files={"screenshot": ("s.png", b"<html>", "image/png")},
            headers=auth,
        ).status_code
        == 415
    )
    assert client.post("/support/messages", data={"kind": "bug", "message": "x"}).status_code == 401


def test_learn_habits_off_stops_recording(client, auth, db, user):
    from app.database.models import Command, Habit
    from app.services import learning_service

    def run(text):
        c = Command(user_id=user.id, command=text, status="completed")
        db.add(c)
        db.commit()
        learning_service.record_outcome(db, c, "completed")

    run("open notepad")
    assert db.query(Habit).filter(Habit.user_id == user.id).count() == 1
    assert client.put("/preferences", json={"key": "learn_habits", "value": "off"}, headers=auth).status_code == 200
    db.expire_all()
    run("open calculator")
    assert db.query(Habit).filter(Habit.user_id == user.id).count() == 1
    assert client.put("/preferences", json={"key": "learn_habits", "value": "maybe"}, headers=auth).status_code == 400
