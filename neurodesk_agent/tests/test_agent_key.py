from fastapi.testclient import TestClient

from agent.main import app

LOCAL = {"host": "127.0.0.1:8002"}


def test_request_without_key_is_refused():
    c = TestClient(app, headers=LOCAL)
    c.headers.pop("X-NeuroDesk-Key")
    assert c.get("/status").status_code == 401
    assert c.post("/agent/stop").status_code == 401


def test_wrong_key_is_refused():
    c = TestClient(app, headers={**LOCAL, "X-NeuroDesk-Key": "nope"})
    assert c.get("/status").status_code == 401


def test_health_check_needs_no_key():
    c = TestClient(app, headers=LOCAL)
    c.headers.pop("X-NeuroDesk-Key")
    assert c.get("/").status_code == 200


def test_right_key_is_accepted():
    assert TestClient(app, headers=LOCAL).get("/agent/stop-status").status_code == 200


def test_web_page_with_key_still_refused():
    c = TestClient(app, headers={**LOCAL, "Origin": "https://evil.example"})
    assert c.get("/agent/stop-status").status_code == 403
