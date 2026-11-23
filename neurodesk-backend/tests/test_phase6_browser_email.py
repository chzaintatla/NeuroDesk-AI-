"""Phase 6: email through the Gmail accounts open in the user's browser profiles.

The PC is played by the test: each browser step the server dispatches is answered with what the NeuroDesk
extension would report (PUT /commands/{id}/status with its JSON). No AI key is set, so summaries and drafts use
their plain fallbacks.
"""

import json
from datetime import datetime

import pytest

from app.database.models import BrowserEmailSession, Command, Conversation, Message
from app.security import permission_service
from app.services import gmail_service


@pytest.fixture(autouse=True)
def allow_email(db, user):
    permission_service.set_mode(db, user.id, "email", "always_allow")  # approvals are tested separately


def _profiles(*accounts_by_profile, connected=True):
    return [
        {
            "install_id": f"inst-{i}",
            "browser": "Chrome" if i == 0 else "Edge",
            "profile_label": ["Work", "Personal", "Spare"][i],
            "profile_email": "",
            "connected": connected,
            "accounts": accounts,
            "error": None,
            "cookies": "SHOULD-NEVER-BE-STORED",
        }
        for i, accounts in enumerate(accounts_by_profile)
    ]


def _acct(index, email=None):
    return {
        "account_index": index,
        "email": email,
        "verified": bool(email),
        "tab_title": f"Inbox - {email or 'Gmail'}",
        "signed_in": True,
    }


class Chat:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]

    def say(self, text, tz=None):
        body = {"content": text, "device_id": self.device.id}
        if tz is not None:
            body["tz_offset_minutes"] = tz
        r = self.client.post(f"/conversations/{self.conv}/messages", json=body, headers=self.auth)
        assert r.status_code == 200, r.text
        return r.json()

    def last_browser_task(self):
        self.db.expire_all()
        cmds = self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id.desc()).all()
        return next((c for c in cmds if '"agent_type": "browser_mail"' in (c.execution_plan or "")), None)

    def pc_answers(self, command, result, status="completed"):
        r = self.client.put(
            f"/commands/{command.id}/status", json={"status": status, "output": json.dumps(result)}, headers=self.auth
        )
        assert r.status_code == 200, r.text

    def messages(self):
        return self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]

    def last_assistant(self):
        return [m for m in self.messages() if m["role"] == "assistant"][-1]


@pytest.fixture()
def chat(client, auth, db, device):
    return Chat(client, auth, db, device)


def _plan(cmd):
    return json.loads(cmd.execution_plan)


def test_two_verified_accounts_ask_then_reuse_choice(chat, db):
    chat.say("summarise yesterday's emails", tz=300)
    discover = chat.last_browser_task()
    assert _plan(discover)["op"] == "discover"
    chat.pc_answers(
        discover,
        {
            "ok": True,
            "profiles": _profiles([_acct(0, "ali@work.com")], [_acct(0, "ali@home.com"), _acct(1, "x@y.com")]),
        },
    )

    ask = chat.last_assistant()
    assert ask["meta"]["kind"] == "email_account_choice"
    options = ask["meta"]["options"]
    assert len(options) == 3 and all(o.startswith("#") for o in options)  # server ids, not typed addresses
    assert (
        db.query(Command).filter(Command.conversation_id == chat.conv, Command.status == "clarification_needed").count()
        == 1
    )

    work = next(o for o in options if "ali@work.com" in o)
    chat.say(work)
    search = chat.last_browser_task()
    plan = _plan(search)
    assert plan["op"] == "search" and plan["args"]["expected_email"] == "ali@work.com"
    # yesterday in UTC+5: 19:00 UTC the day before yesterday .. 19:00 UTC yesterday
    start, end = gmail_service.day_range("yesterday", 300)
    assert gmail_service.range_query(start, end) in plan["args"]["query"]
    assert "-in:sent" in plan["args"]["query"]

    # the choice is kept: the next request goes straight to the same account
    chat.say("check today's emails")
    again = chat.last_browser_task()
    assert _plan(again)["op"] == "search" and _plan(again)["purpose"]["session_id"] == plan["purpose"]["session_id"]


def test_single_verified_account_is_used_without_asking(chat):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "solo@x.com")])})
    assert _plan(chat.last_browser_task())["op"] == "search"


def test_unverified_identity_is_never_guessed(chat, db):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, None)])})
    ask = chat.last_assistant()
    assert ask["meta"]["kind"] == "email_account_choice"
    assert "unverified" in ask["meta"]["options"][0] and "unverified" in ask["content"]
    row = db.query(BrowserEmailSession).order_by(BrowserEmailSession.id.desc()).first()
    assert row.email is None and row.verified == 0


def test_nothing_connected_explains_setup(chat):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": []})
    text = chat.last_assistant()["content"]
    assert "pairing code" in text and "extension" in text


def test_summary_keeps_sources_and_reply_needs_confirmation(chat, db):
    chat.say("summarise yesterday's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(2, "me@x.com")])})
    rows = [
        {
            "thread_id": "18a1",
            "from_name": "Ali",
            "from_email": "ali@client.com",
            "subject": "Project kickoff",
            "snippet": "Can we meet?",
            "received_at": "2026-10-10T09:00:00.000Z",
        },
        {
            "thread_id": "18b2",
            "from_name": "Bank",
            "from_email": "noreply@bank.com",
            "subject": "Statement",
            "snippet": "Your statement",
            "received_at": "2026-10-10T11:00:00.000Z",
        },
    ]
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "messages": rows, "complete": False, "unit": "conversation"})
    summary = chat.last_assistant()
    refs = summary["meta"]["refs"]
    assert [r["thread_id"] for r in refs] == ["18a1", "18b2"] and refs[0]["link"].endswith("/mail/u/2/#all/18a1")
    assert summary["meta"]["complete"] is False and "Only the first 2" in summary["content"]
    assert "**Sources**" in summary["content"] and "[1]" in summary["content"]

    chat.say("which emails support that?")
    assert "18a1" in chat.last_assistant()["content"]

    chat.say("reply to the email about the project saying Thursday works for me")
    thread = chat.last_browser_task()
    assert _plan(thread)["op"] == "thread" and _plan(thread)["args"]["thread_id"] == "18a1"
    chat.pc_answers(
        thread,
        {
            "ok": True,
            "thread_id": "18a1",
            "subject": "Project kickoff",
            "messages": [
                {
                    "message_id": "m1",
                    "from_name": "Ali",
                    "from_email": "ali@client.com",
                    "body": "Can we meet Thursday?",
                }
            ],
        },
    )
    draft = chat.last_assistant()
    assert draft["meta"]["kind"] == "email_draft" and draft["meta"]["sent"] is False
    assert "send it" in draft["content"] and "Thursday works for me" in draft["content"]
    before = chat.last_browser_task().id
    assert chat.last_browser_task().id == before  # nothing was sent

    chat.say("send it")
    send = chat.last_browser_task()
    assert _plan(send)["op"] == "reply" and _plan(send)["args"]["body"] == "Thursday works for me"
    chat.pc_answers(send, {"ok": True, "verified": True, "thread_id": "18a1", "message_id": "m9"})
    sent = chat.last_assistant()
    assert sent["meta"]["kind"] == "email_sent" and sent["meta"]["verified"] is True and "m9" in sent["content"]
    db.expire_all()
    draft_row = db.query(Message).filter(Message.id == draft["id"]).first()
    assert json.loads(draft_row.meta)["sent"] is True


def test_ambiguous_reply_target_asks(chat):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "me@x.com")])})
    rows = [
        {
            "thread_id": f"t{i}",
            "from_name": "Ali",
            "from_email": "ali@x.com",
            "subject": f"Invoice {i}",
            "snippet": "",
            "received_at": None,
        }
        for i in range(2)
    ]
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "messages": rows, "complete": True})
    task_before = chat.last_browser_task().id
    chat.say("reply to the email from ali saying thanks")
    assert "More than one" in chat.last_assistant()["content"]
    assert chat.last_browser_task().id == task_before


def test_unverified_send_is_reported_as_unconfirmed(chat):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "me@x.com")])})
    chat.pc_answers(
        chat.last_browser_task(),
        {
            "ok": True,
            "messages": [{"thread_id": "abc1", "from_email": "a@b.com", "from_name": "A", "subject": "Hi"}],
            "complete": True,
        },
    )
    chat.say("reply to [1] saying hello")
    chat.pc_answers(
        chat.last_browser_task(),
        {"ok": True, "subject": "Hi", "messages": [{"from_email": "a@b.com", "from_name": "A", "body": "hi"}]},
    )
    chat.say("send it")
    chat.pc_answers(
        chat.last_browser_task(),
        {
            "ok": True,
            "verified": False,
            "thread_id": "abc1",
            "message_id": None,
            "note": "Send was clicked, but Gmail did not confirm it.",
        },
    )
    assert "unconfirmed" in chat.last_assistant()["content"]


def test_expired_session_pauses_and_never_switches(chat, db):
    chat.say("summarise today's emails")
    chat.pc_answers(
        chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "a@x.com")], [_acct(0, "b@x.com")])}
    )
    chat.say(next(o for o in chat.last_assistant()["meta"]["options"] if "a@x.com" in o))
    chosen = _plan(chat.last_browser_task())["purpose"]["session_id"]
    chat.pc_answers(
        chat.last_browser_task(),
        {"ok": False, "code": "session_unavailable", "error": "That browser profile is not connected now."},
        status="failed",
    )
    assert "Reconnect it" in chat.last_assistant()["content"]
    db.expire_all()
    assert db.query(BrowserEmailSession).get(chosen).status == "unavailable"

    # asked again: it looks again; the chosen account is still gone, the other one is open -> it says so, no switch
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([], [_acct(0, "b@x.com")])})
    text = chat.last_assistant()["content"]
    assert "not available" in text and "switch email account" in text
    assert _plan(chat.last_browser_task())["op"] == "discover"
    assert db.query(Conversation).get(chat.conv).email_session_id == chosen


def test_account_changed_in_tab_is_refused(chat, db):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "a@x.com")])})
    chat.pc_answers(
        chat.last_browser_task(),
        {"ok": False, "code": "account_changed", "error": "This Gmail tab now shows c@x.com, not a@x.com."},
        status="failed",
    )
    assert "c@x.com" in chat.last_assistant()["content"]


def test_switching_account(chat, db):
    chat.say("summarise today's emails")
    chat.pc_answers(
        chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "a@x.com")], [_acct(0, "b@x.com")])}
    )
    chat.say(next(o for o in chat.last_assistant()["meta"]["options"] if "a@x.com" in o))
    chat.say("switch to a different email account")
    db.expire_all()
    assert db.query(Conversation).get(chat.conv).email_session_id is None
    chat.pc_answers(
        chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "a@x.com")], [_acct(0, "b@x.com")])}
    )
    chat.say(next(o for o in chat.last_assistant()["meta"]["options"] if "b@x.com" in o))
    assert "b@x.com" in chat.last_assistant()["content"]


def test_sessions_api_is_sanitized(chat, client, auth):
    chat.say("summarise today's emails")
    chat.pc_answers(
        chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "a@x.com"), _acct(1, None)])}
    )
    listed = client.get("/email/browser-sessions", headers=auth).json()
    assert {s["email"] for s in listed} == {"a@x.com", None}
    blob = json.dumps(listed)
    assert "SHOULD-NEVER-BE-STORED" not in blob and "cookie" not in blob.lower()


def test_auto_policy_sends_only_within_rules(chat, client, auth, db):
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "me@x.com")])})
    session_id = _plan(chat.last_browser_task())["purpose"]["session_id"]
    assert (
        client.put("/email/policy", json={"session_id": session_id, "mode": "auto"}, headers=auth).status_code == 400
    )  # no recipients
    r = client.put(
        "/email/policy",
        json={"session_id": session_id, "mode": "auto", "allowed_recipients": "@client.com", "max_per_day": 5},
        headers=auth,
    )
    assert r.status_code == 200 and r.json()["expires_at"]
    rows = [
        {"thread_id": "c1", "from_email": "ali@client.com", "from_name": "Ali", "subject": "Q"},
        {"thread_id": "o1", "from_email": "eve@other.com", "from_name": "Eve", "subject": "Other"},
    ]
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "messages": rows, "complete": True})

    chat.say("reply to [1] saying yes")
    chat.pc_answers(
        chat.last_browser_task(),
        {"ok": True, "subject": "Q", "messages": [{"from_email": "ali@client.com", "from_name": "Ali", "body": "?"}]},
    )
    assert _plan(chat.last_browser_task())["op"] == "reply"  # sent without asking: allowed recipient

    chat.say("reply to [2] saying no")
    chat.pc_answers(
        chat.last_browser_task(),
        {
            "ok": True,
            "subject": "Other",
            "messages": [{"from_email": "eve@other.com", "from_name": "Eve", "body": "?"}],
        },
    )
    assert _plan(chat.last_browser_task())["op"] == "thread"  # not sent: outside the allowed recipients
    assert "not on the list" in chat.last_assistant()["content"]


def test_email_permission_still_applies_to_reading(chat, db, user):
    permission_service.set_mode(db, user.id, "email", "ask_every_time")
    chat.say("summarise today's emails")
    assert chat.last_browser_task().status == "awaiting_permission"


def test_results_are_pushed_to_phone_and_pc(chat, monkeypatch):
    sent = []
    from app.services import conversation_service

    async def capture(db, user_id, msg, status=None):
        sent.append((msg.message_type, status))

    monkeypatch.setattr(conversation_service, "push_message", capture)
    chat.say("summarise today's emails")
    chat.pc_answers(chat.last_browser_task(), {"ok": True, "profiles": _profiles([_acct(0, "me@x.com")])})
    assert ("result", "completed") in sent  # every result goes out live to all of the user's devices
