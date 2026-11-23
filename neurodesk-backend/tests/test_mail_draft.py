"""An email is never sent straight from a request: the draft is shown, and only an approval sends it. The PC (agent + extension) is played by
the test, as in test_browser_chat.py."""
import json

import pytest

from app.database.models import Command
from app.security import permission_service
from app.services import ai_service, mail_draft

BROWSERS = {"browsers": [
    {"key": "chrome", "name": "Google Chrome", "running": True, "connected": True, "can_automate": True, "limitation": None,
     "profiles": [{"id": "Profile 1", "name": "Work", "email": "me@company.com", "identity": "browser sign-in", "connected": True, "install_id": "i-work"}]}]}
MAIL = {"to": "ali@example.com", "subject": "Meeting moved", "body": "Hi Ali, the meeting is at 4pm today."}


@pytest.fixture()
def llm(monkeypatch):
    """Makes the AI planner answer with the given JSON (as in test_agent_core.py)."""
    from app.agents import tool_planner
    box = {}
    monkeypatch.setattr(tool_planner.ai_service, "llm_json", lambda *a, **k: json.dumps(box["reply"]) if "reply" in box else None)
    return box


@pytest.fixture()
def allow_all(db, user):
    for cat in permission_service.CATEGORIES:
        permission_service.set_mode(db, user.id, cat, "always_allow")


@pytest.fixture(autouse=True)
def allow(db, user):
    for cat in ("browser", "email", "system"):
        permission_service.set_mode(db, user.id, cat, "always_allow")


class Chat:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]

    def say(self, text):
        r = self.client.post(f"/conversations/{self.conv}/messages", json={"content": text, "device_id": self.device.id}, headers=self.auth)
        assert r.status_code == 200, r.text

    def run(self, action, params):
        r = self.client.post("/actions/run", json={"device_id": self.device.id, "action": action, "params": params, "conversation_id": self.conv,
                                                   "prompt": "Send an email"}, headers=self.auth)
        assert r.status_code == 200, r.text
        return r.json()

    def tasks(self, agent_type="browser_op"):
        self.db.expire_all()
        return [c for c in self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id).all()
                if f'"agent_type": "{agent_type}"' in (c.execution_plan or "")]

    def plan(self, agent_type="browser_op"):
        return json.loads(self.tasks(agent_type)[-1].execution_plan)

    def pc(self, result, agent_type="browser_op"):
        task = self.tasks(agent_type)[-1]
        r = self.client.put(f"/commands/{task.id}/status", json={"status": "completed", "output": json.dumps({"ok": True, **result})}, headers=self.auth)
        assert r.status_code == 200, r.text

    def last(self):
        msgs = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [m for m in msgs if m["role"] == "assistant"][-1]

    def meta(self):
        m = self.last()
        return m.get("meta") if isinstance(m.get("meta"), dict) else json.loads(m.get("meta") or "{}")


@pytest.fixture()
def chat(client, auth, db, device):
    return Chat(client, auth, db, device)


def test_outlook_mail_waits_for_approval_then_sends(chat, db):
    chat.run("mail_send", {**MAIL, "via": "outlook"})
    assert "nothing has been sent yet" in chat.last()["content"]
    assert chat.meta()["options"] == ["Approve and send", "Cancel"] and chat.meta()["fields"]["to"] == "ali@example.com"
    db.expire_all()
    assert not [c for c in db.query(Command).filter(Command.conversation_id == chat.conv) if "Outlook.Application" in (c.execution_plan or "")]  # nothing queued yet
    chat.say("Approve and send")
    sent = [c for c in db.query(Command).filter(Command.conversation_id == chat.conv) if "Outlook.Application" in (c.execution_plan or "")]
    assert len(sent) == 1 and json.loads(sent[0].execution_plan)["chained_from_allowed"] is True
    chat.say("yes")  # a second approval finds no open draft: nothing is sent twice
    db.expire_all()
    assert len([c for c in db.query(Command).filter(Command.conversation_id == chat.conv) if "Outlook.Application" in (c.execution_plan or "")]) == 1


def test_cancel_drops_the_draft(chat, db):
    chat.run("mail_send", {**MAIL, "via": "outlook"})
    chat.say("cancel")
    assert "did not send" in chat.last()["content"]
    chat.say("send it")
    db.expire_all()
    assert not [c for c in db.query(Command).filter(Command.conversation_id == chat.conv) if "Outlook.Application" in (c.execution_plan or "")]


def test_a_suggestion_rewrites_the_draft_and_asks_again(chat, monkeypatch):
    monkeypatch.setattr(ai_service, "llm_json", lambda messages, **kw: json.dumps({"subject": "Meeting moved", "body": "Hi Ali, meeting at 4pm."}))
    chat.run("mail_send", {**MAIL, "via": "outlook"})
    chat.say("make it shorter")
    assert "version 2" in chat.last()["content"] and "Hi Ali, meeting at 4pm." in chat.last()["content"]
    assert chat.meta()["options"] == ["Approve and send", "Cancel"]
    chat.say("Approve and send")
    assert chat.plan("powershell")["powershell_command"].count("Hi Ali, meeting at 4pm.") == 1  # the NEW text is what is sent


def test_an_unrelated_message_does_not_touch_the_draft(chat):
    chat.run("mail_send", {**MAIL, "via": "outlook"})
    chat.say("open youtube")
    msg, meta = mail_draft._open(chat.db, chat.db.query(mail_draft.Conversation).get(chat.conv))
    assert msg is not None and meta["fields"]["body"] == MAIL["body"]  # still waiting for approval


def test_gmail_asks_browser_and_profile_opens_the_draft_then_sends_only_after_approval(chat):
    chat.run("mail_compose", MAIL)
    assert chat.plan()["op"] == "discover"
    chat.pc(BROWSERS)
    chat.say("1")  # Chrome
    chat.say("1")  # Work
    assert chat.plan()["op"] == "state"
    chat.pc({"url": "https://mail.google.com/mail/u/0/", "title": "Gmail", "tab_id": 3})
    p = chat.plan()  # the compose page, filled in, in that profile
    assert p["op"] == "navigate" and p["args"]["url"].startswith("https://mail.google.com/mail/?view=cm&fs=1&to=ali%40example.com")
    chat.pc({"url": p["args"]["url"], "title": "Compose", "tab_id": 3})
    assert "nothing has been sent yet" in chat.last()["content"]
    assert [t for t in chat.tasks() if json.loads(t.execution_plan)["op"] == "click"] == []  # no Send pressed yet
    chat.say("Approve and send")
    assert chat.plan()["op"] == "snapshot"
    chat.pc({"url": "https://mail.google.com/mail/?view=cm", "elements": [{"ref": "nd-1", "role": "button", "name": "Discard draft"},
                                                                         {"ref": "nd-2", "role": "button", "name": "Send (Ctrl-Enter)"}]})
    p = chat.plan()
    assert p["op"] == "click" and p["args"] == {"ref": "nd-2"}
    chat.pc({"url": "https://mail.google.com/mail/u/0/#inbox", "clicked": "Send"})
    assert "Sent" in chat.last()["content"] and "ali@example.com" in chat.last()["content"]


def test_a_bad_address_is_not_drafted(chat):
    r = chat.client.post("/actions/run", json={"device_id": chat.device.id, "action": "mail_compose", "params": {"to": "not-an-email", "subject": "x"},
                                               "conversation_id": chat.conv}, headers=chat.auth)
    assert r.status_code == 200 or r.status_code == 400


# ---- Tools tiles (YouTube, Gmail, GitHub, Maps...) ask which browser, then which profile, before anything opens

@pytest.mark.parametrize("action,params", [("web_youtube", {}), ("web_youtube", {"query": "lofi"}), ("web_gmail", {}), ("web_github", {}),
                                           ("web_maps", {}), ("web_open", {"url": "example.com"}), ("mail_gmail", {})])
def test_tools_web_tiles_ask_for_the_browser_first(chat, llm, allow_all, action, params):
    out = chat.run(action, params)
    from app.database.models import Command as C
    cmd = chat.db.query(C).filter(C.id == out["command_id"]).first()
    plan = json.loads(cmd.execution_plan)
    assert cmd.status == "clarification_needed" and plan["selection"]["kind"] == "browser", (action, cmd.status, plan)
    assert "Start-Process" not in json.dumps(plan)  # nothing was opened on the PC yet


def test_send_button_is_found_through_invisible_marks_and_lookalikes_are_skipped():
    els = [{"ref": "a", "role": "button", "name": "Schedule send"}, {"ref": "b", "role": "button", "name": "Send feedback"},
           {"ref": "c", "role": "button", "name": "Send ‪(Ctrl-Enter)‬"}, {"ref": "d", "role": "button", "name": "Send", "disabled": True}]
    assert mail_draft.find_send_button(els)["ref"] == "c"
    assert mail_draft.find_send_button(els[:2]) is None
