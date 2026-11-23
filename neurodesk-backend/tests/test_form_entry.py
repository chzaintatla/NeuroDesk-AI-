"""Starting a form from the apps: a chat shows which browser it uses (forms need one), and a form can be started
from a chat message such as the phone sends."""

from app.database.models import Conversation


def _conv(client, auth):
    return client.post("/conversations", json={}, headers=auth).json()["id"]


def test_a_chat_without_a_browser_says_so(client, auth):
    cid = _conv(client, auth)
    out = client.get(f"/conversations/{cid}", headers=auth).json()
    assert out["browser_label"] is None
    body = client.get("/conversations", headers=auth).json()
    items = body["items"] if isinstance(body, dict) else body
    assert [c["browser_label"] for c in items if c["id"] == cid] == [None]


def test_a_chat_with_a_browser_names_it(client, auth, db):
    cid = _conv(client, auth)
    conv = db.query(Conversation).get(cid)
    conv.browser_install_id, conv.browser_label = "inst-1", "Chrome · Work (me@company.com)"
    db.commit()
    assert client.get(f"/conversations/{cid}", headers=auth).json()["browser_label"] == "Chrome · Work (me@company.com)"
    conv.browser_install_id = None  # the browser was disconnected: the label alone does not count
    db.commit()
    assert client.get(f"/conversations/{cid}", headers=auth).json()["browser_label"] is None


def test_the_message_the_phone_sends_starts_a_form_or_explains_what_is_missing(client, auth, device, db):
    cid = _conv(client, auth)
    r = client.post(
        f"/conversations/{cid}/messages",
        headers=auth,
        json={
            "content": "Fill this form https://forms.example.com/apply\nName: Zain Ahmed\nEmail: zain@example.com",
            "device_id": device.id,
        },
    )
    assert r.status_code == 200
    texts = [m["content"] for m in client.get(f"/conversations/{cid}/messages", headers=auth).json()["messages"]]
    # no browser has been chosen for this chat yet, so the form waits and the browsers on the PC are looked up to ask which one
    assert any("Which browser should I open this form in" in t for t in texts), texts


def test_the_phones_messages_are_not_mistaken_for_a_guided_flow(client, auth):
    """The phone checks every message with /flows/interpret first (open-a-site and find-a-file helpers). The form
    request and the browser choice must go on to the chat, not be turned into one of those."""
    for text in (
        "Fill this form https://forms.example.com/apply\nFull name: Zain Ahmed\nEmail: zain@example.com\nCity: Lahore",
        "Fill this form https://forms.gle/abc123\nUse my saved details and show me the draft",
        "Fill this form https://forms.example.com/apply",
        "browser automation",
    ):
        r = client.post("/flows/interpret", json={"text": text}, headers=auth)
        assert r.status_code == 200 and r.json().get("flow") is None, (text, r.json())
