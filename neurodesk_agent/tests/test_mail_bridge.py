"""The extension bridge: only the extension (with the pairing code) may connect, and only safe fields leave it."""
import json

from fastapi.testclient import TestClient
import pytest
from starlette.websockets import WebSocketDisconnect

from agent.main import app
from agent.services import mail_bridge


@pytest.fixture(autouse=True)
def code(tmp_path, monkeypatch):
    monkeypatch.setattr(mail_bridge, "_CODE_FILE", tmp_path / "code.txt")
    monkeypatch.setattr(mail_bridge, "_DIR", tmp_path)
    mail_bridge.bridge.connections.clear()
    return mail_bridge.pair_code()


def test_web_page_origin_is_refused():
    client = TestClient(app)
    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect("/ext", headers={"origin": "https://evil.example", "host": "127.0.0.1:8002"}) as ws:
            ws.receive_text()


def test_wrong_pairing_code_is_refused():
    client = TestClient(app)
    with client.websocket_connect("/ext", headers={"origin": "chrome-extension://abc", "host": "127.0.0.1:8002"}) as ws:
        ws.send_text(json.dumps({"type": "hello", "pair_code": "WRONG", "install_id": "i1"}))
        assert json.loads(ws.receive_text())["type"] == "pair_failed"


def test_paired_handshake(code):
    client = TestClient(app)
    with client.websocket_connect("/ext", headers={"origin": "chrome-extension://abc", "host": "127.0.0.1:8002"}) as ws:
        ws.send_text(json.dumps({"type": "hello", "pair_code": code, "install_id": "i1", "browser": "Chrome", "profile_label": "Work"}))
        assert json.loads(ws.receive_text())["type"] == "paired"


def test_discovery_keeps_only_safe_fields():
    import asyncio

    class FakeExtension:
        def __init__(self):
            self.conn = None

        async def send_text(self, raw):
            req = json.loads(raw)
            answer = {"id": req["id"], "result": {"ok": True, "accounts": [
                {"account_index": 1, "email": "a@x.com", "verified": True, "tab_title": "Inbox", "cookie": "SID=secret"},
                {"account_index": 2, "email": "", "verified": True}]}}
            asyncio.get_running_loop().call_soon(mail_bridge.bridge.on_message, self.conn, json.dumps(answer))

    async def run():
        ext = FakeExtension()
        ext.conn = await mail_bridge.bridge.attach(ext, {"install_id": "i1", "browser": "Chrome", "profile_label": "Work"})
        return await mail_bridge.bridge.discover()

    res = asyncio.run(run())
    first, second = res["profiles"][0]["accounts"]
    assert first == {"account_index": 1, "email": "a@x.com", "verified": True, "tab_title": "Inbox", "signed_in": True}
    assert second["verified"] is False  # "verified" without an address is not trusted
    assert res["profiles"][0]["browser"] == "Chrome" and res["profiles"][0]["profile_label"] == "Work"


def test_request_to_missing_profile_says_unavailable():
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    r = client.post("/mail/request", json={"op": "search", "install_id": "gone", "args": {}}).json()
    assert r["ok"] is False and r["code"] == "session_unavailable"


def test_unknown_op_rejected():
    client = TestClient(app, headers={"host": "127.0.0.1:8002"})
    assert client.post("/mail/request", json={"op": "read_cookies", "install_id": "x"}).status_code == 400
