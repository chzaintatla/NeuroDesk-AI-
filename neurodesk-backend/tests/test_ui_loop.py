"""Control any app by reading its screen and acting (app/services/ui_loop.py). The model and the PC are played by the test: the model's answers are
scripted, and the PC answers each step with what the agent returns."""

import json
import uuid

import pytest

from app.database.models import Command, InstalledApplication
from app.security import permission_service
from app.services import ui_loop
from app.websocket.manager import manager

EL = [
    {"id": 1, "type": "Document", "name": "Text editor", "enabled": True, "auto_id": ""},
    {"id": 2, "type": "Button", "name": "Save", "enabled": True, "auto_id": ""},
    {"id": 3, "type": "Button", "name": "Send", "enabled": True, "auto_id": ""},
    {"id": 4, "type": "Edit", "name": "Password", "enabled": True, "auto_id": "pwd"},
    {"id": 5, "type": "Button", "name": "Disabled thing", "enabled": False, "auto_id": ""},
]


# ---------------------------------------------------------------- the model's answers are checked


def js(**k):
    return json.dumps(k)


@pytest.mark.parametrize(
    "reply,ok",
    [
        (js(action="click", element=2, reason="save it"), True),
        (js(action="focus", element=1), True),
        (js(action="type", element=1, text="hello"), True),
        (js(action="click", element=99), False),
        (js(action="click", element="two"), False),
        (js(action="click"), False),
        (js(action="click", element=5), False),
        (js(action="type", element=2, text="hi"), False),
        (js(action="type", element=1, text=""), False),
        (js(action="type", element=1), False),
        (js(action="type", element=1, text="x" * 501), False),
        (js(action="type", element=4, text="secret"), False),
        (js(action="format_c", element=1), False),
        ("not json", False),
        ("[1]", False),
        (None, False),
        ("", False),
        (js(action="done", reason="it shows the text"), True),
        (js(action="give_up", reason="no way"), True),
        (js(action="ask_user", question="Which chat?"), True),
        (js(action="ask_user"), False),
    ],
)
def test_only_valid_steps_on_listed_controls_are_accepted(reply, ok):
    assert (ui_loop.parse_decision(reply, EL) is not None) == ok


def test_a_decision_carries_what_the_loop_needs():
    d = ui_loop.parse_decision(js(action="type", element=1, text="hello", reason="write the greeting"), EL)
    assert d == {
        "action": "type",
        "element": 1,
        "label": "Text editor",
        "type": "Document",
        "reason": "write the greeting",
        "text": "hello",
    }


def test_the_model_sees_the_goal_history_values_and_numbers():
    el = [
        {"id": 1, "type": "Edit", "name": "Search", "enabled": True, "value": "chairs"},
        {"id": 2, "type": "Button", "name": "Go", "enabled": False},
    ]
    m = ui_loop.build_messages("find chairs", "Shop", "Shop - Home", el, ['Type into "Search"'])
    body = m[1]["content"]
    assert (
        "Goal: find chairs" in body
        and "1. [Edit] Search = 'chairs'" in body
        and "2. [Button] Go (disabled)" in body
        and "1. Type into" in body
    )
    assert "ONE step at a time" in m[0]["content"] and "password" in m[0]["content"]


@pytest.mark.parametrize(
    "label,risky",
    [
        ("Send", True),
        ("Delete", True),
        ("Pay now", True),
        ("Place order", True),
        ("Sign out", True),
        ("Confirm", True),
        ("Save", False),
        ("Search", False),
        ("New chat", False),
        ("Settings", False),
        ("Sender name", False),
    ],
)
def test_steps_that_send_delete_or_pay_need_the_users_yes(label, risky):
    d = {"action": "click", "element": 1, "label": label, "type": "Button"}
    assert bool(ui_loop.risky_reason(d)) == risky


def test_typing_into_a_payment_field_needs_a_yes():
    assert ui_loop.risky_reason({"action": "type", "label": "Card number", "text": "1"}) and not ui_loop.risky_reason(
        {"action": "type", "label": "Search", "text": "x"}
    )


def test_decide_never_raises_when_the_model_is_down():
    def boom(*a, **k):
        raise RuntimeError("429")

    assert ui_loop.decide("g", "App", "t", EL, [], ask=boom) is None
    assert ui_loop.decide("g", "App", "t", EL, [], ask=lambda *a, **k: js(action="click", element=2))["label"] == "Save"


# ---------------------------------------------------------------- the loop in the chat


@pytest.fixture(autouse=True)
def allow(db, user, monkeypatch, device):
    for cat in ("applications", "terminal"):
        permission_service.set_mode(db, user.id, cat, "always_allow")
    monkeypatch.setattr(manager, "has_desktop", lambda did: True)
    ui_loop.CANCELLED.clear()
    db.add(InstalledApplication(device_id=device.id, name="Notepad", app_id=uuid.uuid4().hex[:32], launchable=True))
    db.commit()


class Loop:
    def __init__(self, client, auth, db, device, monkeypatch):
        self.client, self.auth, self.db, self.device, self.mp = client, auth, db, device, monkeypatch
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]
        self.script = []
        self.asked = []
        monkeypatch.setattr(ui_loop, "decide", self._decide)

    def _decide(self, goal, app, title, elements, history, ask=None, readouts=None):
        self.asked.append({"goal": goal, "history": list(history), "n": len(elements)})
        return self.script.pop(0) if self.script else None

    def say(self, text):
        r = self.client.post(
            f"/conversations/{self.conv}/messages",
            json={"content": text, "device_id": self.device.id},
            headers=self.auth,
        )
        assert r.status_code == 200, r.text

    def tasks(self):
        self.db.expire_all()
        return [
            c
            for c in self.db.query(Command).filter(Command.conversation_id == self.conv).order_by(Command.id).all()
            if '"ui_loop"' in (c.execution_plan or "")
        ]

    def plan(self):
        return json.loads(self.tasks()[-1].execution_plan)

    def pc(self, result, ok=True):
        assert self.tasks(), "no loop task; messages: " + repr(self.messages())
        task = self.tasks()[-1]
        body = {"ok": ok, **result}
        r = self.client.put(
            f"/commands/{task.id}/status", json={"status": "completed", "output": json.dumps(body)}, headers=self.auth
        )
        assert r.status_code == 200, r.text

    def tree(self, elements=EL, title="Untitled - Notepad", hwnd=77):
        self.pc({"hwnd": hwnd, "title": title, "elements": elements})

    def messages(self):
        m = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [x["content"] for x in m if x["role"] == "assistant"]

    def last(self):
        return self.messages()[-1]


@pytest.fixture()
def loop(client, auth, db, device, monkeypatch):
    return Loop(client, auth, db, device, monkeypatch)


def D(action, element=None, label="", text=None, reason="", type_="Button", **k):
    return {
        "action": action,
        **({"element": element, "label": label, "type": type_} if element else {}),
        **({"text": text} if text else {}),
        "reason": reason,
        **k,
    }


def test_type_then_done(loop):
    loop.script = [
        D("type", 1, "Text editor", "hello", "write the greeting", "Document"),
        D("done", reason="the document shows hello"),
    ]
    loop.say("use notepad to write hello")
    p = loop.plan()
    assert p["op"] == "ui_tree" and p["args"] == {"name": "notepad"} and p["chained_from_allowed"] is True
    assert "step by step" in loop.messages()[-2]
    loop.tree()
    p = loop.plan()
    assert p["op"] == "ui_act" and p["args"] == {"hwnd": 77, "element": 1, "action": "type", "text": "hello"}
    loop.pc({"action": "type", "element": 1})
    said = " | ".join(loop.messages())
    assert 'Step 1: Type into "Text editor"' in said and "write the greeting" in said
    assert loop.plan()["op"] == "ui_tree" and loop.plan()["args"] == {"hwnd": 77}  # reads the window again
    loop.tree([{**EL[0], "value": "hello"}])
    assert (
        "Done in notepad after 1 step(s)" in loop.last()
        and "Text editor: hello" in loop.last()
        and "check it if it matters" in loop.last()
    )
    assert loop.asked[1]["history"] == [
        'Type into "Text editor" ← "hello" — write the greeting'
    ]  # the model is told what was done


def test_an_app_that_is_not_installed_is_not_taken_over(loop):
    loop.say("use fakeapp to do something fancy now")
    assert not loop.tasks()


def test_ordinary_requests_are_not_taken_over(loop):
    for text in ("open notepad", "use the downloads folder to find my cv", "in the browser, open youtube"):
        loop.say(text)
    assert not loop.tasks()


def test_the_in_app_wording_works_too(loop):
    loop.script = [D("done", reason="already there")]
    loop.say("in the notepad app, check that it is empty")
    assert loop.plan()["op"] == "ui_tree"
    loop.tree()
    assert "Done in notepad" in loop.last()


def test_a_risky_step_waits_for_a_yes(loop):
    loop.script = [D("click", 3, "Send", reason="send the message"), D("done", reason="sent")]
    loop.say("use notepad to send the message")
    loop.tree()
    n = len(loop.tasks())
    assert (
        'I\'m asking first because it would click "Send"' in loop.last() and len(loop.tasks()) == n
    )  # nothing was clicked
    loop.say("yes")
    p = loop.plan()
    assert p["op"] == "ui_act" and p["args"]["element"] == 3 and p["args"]["action"] == "click"
    loop.pc({"action": "click", "element": 3})
    loop.say("what is the weather")  # unrelated chat does not confirm anything
    assert len([t for t in loop.tasks() if json.loads(t.execution_plan)["op"] == "ui_act"]) == 1


def test_no_to_a_risky_step_stops(loop):
    loop.script = [D("click", 3, "Send")]
    loop.say("use notepad to send the message")
    loop.tree()
    loop.say("no")
    assert "I stopped" in loop.last()
    n = len(loop.tasks())
    loop.say("yes")
    assert len(loop.tasks()) == n  # the old question is used up


def test_a_question_for_the_user_pauses_and_the_answer_continues(loop):
    loop.script = [
        {"action": "ask_user", "question": "Which chat should I open?", "reason": ""},
        D("click", 2, "Save", reason="open it"),
    ]
    loop.say("use notepad to open a chat")
    loop.tree()
    assert "Which chat should I open?" in loop.last()
    n = len(loop.tasks())
    loop.say("the one with Ali")
    assert len(loop.tasks()) == n + 1 and loop.plan()["op"] == "ui_tree" and loop.plan()["args"] == {"hwnd": 77}
    loop.tree()
    assert "the user answered: the one with Ali" in loop.asked[-1]["goal"]


def test_stop_ends_it_before_the_next_step(loop):
    loop.script = [D("click", 2, "Save", reason="save"), D("click", 2, "Save")]
    loop.say("use notepad to save things")
    loop.tree()
    loop.say("stop")
    n = len(loop.tasks())
    loop.pc({"action": "click", "element": 2})  # the PC finishes the step that was already running
    assert (
        len(loop.tasks()) == n and "Stopped after" not in loop.last() or "Stopped after" in loop.last()
    )  # no further step is sent
    assert len(loop.tasks()) == n


def test_it_gives_up_after_the_step_limit(loop):
    loop.script = [D("click", 2, "Save", reason=f"try {i}") for i in range(ui_loop.MAX_STEPS + 3)]
    loop.say("use notepad to do an endless thing")
    for i in range(ui_loop.MAX_STEPS):
        loop.tree([{**EL[1], "name": f"Save {i}"}])  # the window differs each time, so it is not "stuck"
        loop.pc({"action": "click", "element": 2})
    assert f"I took {ui_loop.MAX_STEPS} steps" in loop.last()


def test_an_unchanged_window_ends_it(loop):
    loop.script = [
        D("click", 2, "Save", reason="a"),
        D("click", 2, "Save", reason="b"),
        D("click", 2, "Save", reason="c"),
    ]
    loop.say("use notepad to save the file")
    loop.tree()
    loop.pc({"action": "click", "element": 2})
    loop.tree()  # identical window after step 1
    loop.pc({"action": "click", "element": 2})
    loop.tree()  # identical again
    assert "Nothing changed in notepad" in loop.last()


def test_two_failed_steps_in_a_row_end_it(loop):
    loop.script = [D("click", 2, "Save"), D("click", 2, "Save"), D("click", 2, "Save")]
    loop.say("use notepad to save the file")
    loop.tree()
    loop.pc({"code": "act_failed", "error": "the control went away"}, ok=False)
    assert loop.plan()["op"] == "ui_tree"  # one failure: look again and let the model adapt
    loop.tree([{**EL[1], "name": "Save as"}])
    loop.pc({"code": "act_failed", "error": "the control went away"}, ok=False)
    assert "couldn't do that in notepad" in loop.last() and "twice in a row" in loop.last()
    assert "FAILED" in loop.asked[1]["history"][0]


def test_model_unavailable_is_said_plainly(loop):
    loop.script = []
    loop.say("use notepad to type hello")
    loop.tree()
    assert "couldn't get a usable next step from the AI model" in loop.last() and "Nothing more was done" in loop.last()


def test_an_app_with_no_controls_gets_the_accessibility_hint(loop):
    loop.say("use notepad to type hello")
    loop.tree([])
    assert "no controls I can use" in loop.last() and "force-renderer-accessibility" in loop.last()


def test_an_app_that_is_not_open_is_reported(loop):
    loop.say("use notepad to type hello")
    loop.pc({"code": "not_open", "error": "notepad is not open. Open it first."}, ok=False)
    assert "not open" in loop.last()
