"""Browser automation from the chat. The PC (agent + NeuroDesk extension) is played by the test: it answers each
dispatched browser step with the JSON the extension returns. The extension's own behaviour in a real Chrome is tested
in neurodesk_agent/tests/test_extension_chrome.py and test_page_ops_chrome.py."""

import json

import pytest

from app.database.models import Command, Conversation
from app.security import permission_service


@pytest.fixture(autouse=True)
def allow(db, user):
    permission_service.set_mode(db, user.id, "browser", "always_allow")


class Chat:
    def __init__(self, client, auth, db, device):
        self.client, self.auth, self.db, self.device = client, auth, db, device
        self.conv = client.post("/conversations", json={}, headers=auth).json()["id"]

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
            if '"agent_type": "browser_op"' in (c.execution_plan or "")
        ]

    def task(self):
        return self.tasks()[-1]

    def plan(self):
        return json.loads(self.task().execution_plan)

    def pc(self, result, status="completed", ok=True):
        task = self.task()
        body = {"ok": ok, **result} if status == "completed" else result
        r = self.client.put(
            f"/commands/{task.id}/status", json={"status": status, "output": json.dumps(body)}, headers=self.auth
        )
        assert r.status_code == 200, r.text

    def messages(self):
        msgs = self.client.get(f"/conversations/{self.conv}/messages?limit=100", headers=self.auth).json()["messages"]
        return [m for m in msgs if m["role"] == "assistant"]

    def last(self):
        return self.messages()[-1]

    def meta(self, m=None):
        m = m or self.last()
        return m.get("meta") if isinstance(m.get("meta"), dict) else json.loads(m.get("meta") or "{}")


@pytest.fixture()
def chat(client, auth, db, device):
    return Chat(client, auth, db, device)


BROWSERS = {
    "browsers": [
        {
            "key": "chrome",
            "name": "Google Chrome",
            "running": True,
            "connected": True,
            "can_automate": True,
            "limitation": None,
            "profiles": [
                {
                    "id": "Profile 1",
                    "name": "Work",
                    "email": "me@company.com",
                    "identity": "browser sign-in",
                    "connected": True,
                    "install_id": "i-work",
                },
                {
                    "id": "Default",
                    "name": "Personal",
                    "email": None,
                    "identity": None,
                    "connected": False,
                    "install_id": None,
                },
            ],
        },
        {
            "key": "firefox",
            "name": "Mozilla Firefox",
            "running": False,
            "connected": False,
            "can_automate": False,
            "profiles": [],
            "limitation": "Firefox is not supported for automation yet (no NeuroDesk add-on for Firefox).",
        },
    ]
}

TABS = [
    {
        "tab_id": 11,
        "window_id": 1,
        "title": "Inbox - me@company.com - Gmail",
        "url": "https://mail.google.com/mail/u/0/",
        "active": False,
    },
    {
        "tab_id": 12,
        "window_id": 1,
        "title": "lofi beats - YouTube",
        "url": "https://www.youtube.com/watch?v=abc",
        "active": True,
    },
    {
        "tab_id": 13,
        "window_id": 1,
        "title": "Flights to Dubai",
        "url": "https://www.google.com/travel/flights?q=x",
        "active": False,
    },
    {
        "tab_id": 14,
        "window_id": 1,
        "title": "lofi beats - YouTube",
        "url": "https://www.youtube.com/watch?v=abc",
        "active": False,
    },
]


def web_results(n, start=0):
    return [
        {
            "title": f"Tool {i}",
            "url": f"https://tool{i}.example.com/" if i % 2 else f"https://blog.example.org/post-{i}",
            "domain": f"tool{i}.example.com" if i % 2 else "blog.example.org",
            "snippet": ("A free AI video generator" if i % 3 == 0 else "Paid AI video editing") + f" number {i}",
        }
        for i in range(start + 1, start + n + 1)
    ]


def connect(chat):
    chat.say("browser automation")
    assert chat.plan()["op"] == "discover"
    chat.pc(BROWSERS)
    assert (
        "Google Chrome" in chat.messages()[-2]["content"]
        and "Firefox is not supported" in chat.messages()[-2]["content"]
    )
    chat.say("1")  # Chrome
    assert "Which Google Chrome profile?" in chat.last()["content"]
    options = chat.meta()["options"]
    assert any("Personal" in o and "@" not in o for o in options)  # no identity is claimed when the browser has none
    assert all(len(o) < 45 for o in options)  # short enough that a phone does not cut the profile's name off
    chat.say("1")  # Work
    p = chat.plan()
    assert p["op"] == "state" and p["install_id"] == "i-work"
    chat.pc({"url": "https://www.youtube.com/watch?v=abc", "title": "lofi beats - YouTube", "tab_id": 12})
    assert "Connected to **Chrome · Work (me@company.com)**" in chat.last()["content"]


def test_discovery_profiles_and_session_stored(chat, db):
    connect(chat)
    db.expire_all()
    conv = db.query(Conversation).filter(Conversation.id == chat.conv).first()
    assert conv.browser_install_id == "i-work" and conv.browser_device_id == chat.device.id


def test_unconnected_profile_is_launched_not_driven(chat):
    chat.say("browser automation")
    chat.pc(BROWSERS)
    chat.say("1")
    chat.say("2")  # Personal: no extension
    p = chat.plan()
    assert p["op"] == "launch" and p["args"] == {"browser": "chrome", "profile_id": "Default"}
    chat.pc({"launched": "Google Chrome", "profile": "Default"})
    assert "install the NeuroDesk Browser Agent extension" in chat.last()["content"]


def test_no_session_means_not_handled(chat):
    chat.say("close the youtube tab")
    assert chat.tasks() == []  # without a chosen profile the browser chat stays out of the way


def test_web_search_20_results_open_compare_filter_more(chat):
    connect(chat)
    chat.say("find 20 websites that offer AI video generation")
    p = chat.plan()
    assert p["op"] == "web_search" and p["args"]["engine"] == "google" and p["args"]["max"] == 20
    assert p["args"]["query"] == "websites that offer AI video generation"
    chat.pc(
        {
            "engine": "google",
            "query": p["args"]["query"],
            "url": "https://www.google.com/search?q=x",
            "results": web_results(20),
        }
    )
    text = chat.last()["content"]
    assert "**20 result(s)**" in text and "https://tool1.example.com/" in text and "home page" in text
    assert "a site is only checked when you open it" in text
    items = chat.meta()["items"]
    assert len(items) == 20 and items[1]["page_type"] == "page" and items[0]["page_type"] == "home page"

    chat.say("open number 5")
    p = chat.plan()
    assert p["op"] == "navigate" and p["args"]["url"] == "https://tool5.example.com/"
    chat.pc({"url": "https://tool5.example.com/", "title": "Tool 5", "tab_id": 12})
    assert "Opened [Tool 5]" in chat.last()["content"]

    chat.say("compare websites 2, 4 and 7")
    text = chat.last()["content"]
    assert "[2] Tool 2" in text and "[4] Tool 4" in text and "[7] Tool 7" in text and "page_type" in text
    assert chat.tasks()[-1].id == chat.task().id  # comparing reads the saved results, no browser step

    chat.say("only show free tools")
    text = chat.last()["content"]
    assert '**6 of 20** results mention "free"' in text and "not checked" in text
    assert [i["title"] for i in chat.meta()["items"]][:2] == ["Tool 3", "Tool 6"] and chat.meta()["items"][0]["n"] == 1

    chat.say("show all results again")
    assert len(chat.meta()["items"]) == 20

    chat.say("show me 20 more")
    p = chat.plan()
    assert p["args"]["start"] == 20 and p["args"]["query"] == "websites that offer AI video generation"
    chat.pc(
        {
            "engine": "google",
            "query": p["args"]["query"],
            "url": "https://www.google.com/search?q=x&start=20",
            "results": web_results(2, 19),
        }
    )  # one repeat (20) and only one new
    text = chat.last()["content"]
    assert "21. **[Tool 21]" in text and "Tool 20]" not in text
    assert "Only 1 of the 20 asked for" in text
    assert len(chat.meta()["items"]) == 21


def test_open_first_three_in_separate_tabs(chat):
    connect(chat)
    chat.say("search the web for AI writing tools")
    chat.pc(
        {
            "engine": "google",
            "query": "AI writing tools",
            "url": "https://www.google.com/search?q=x",
            "results": web_results(5),
        }
    )
    chat.say("open the first three in separate tabs")
    for n in (1, 2, 3):
        p = chat.plan()
        assert p["op"] == "new_tab" and p["args"]["url"] == web_results(5)[n - 1]["url"]
        chat.pc({"url": p["args"]["url"], "title": f"Tool {n}", "tab_id": 100 + n})
        assert any(f"Opened result {n} in a new tab" in m["content"] for m in chat.messages())
    assert len([t for t in chat.tasks() if json.loads(t.execution_plan)["op"] == "new_tab"]) == 3


def test_fewer_results_are_not_padded(chat):
    connect(chat)
    chat.say("search the web for neurodesk ai rare thing")
    chat.pc(
        {
            "engine": "google",
            "query": "neurodesk ai rare thing",
            "url": "https://www.google.com/search?q=x",
            "results": web_results(3),
        }
    )
    assert "Only 3 of the 20 asked for" in chat.last()["content"], (
        [json.loads(t.execution_plan)["args"] for t in chat.tasks()],
        chat.last()["content"][-400:],
    )
    assert len(chat.meta()["items"]) == 3


def test_tab_isolation_close_by_site_number_and_current(chat):
    connect(chat)
    chat.say("show all tabs")
    chat.pc({"tabs": TABS})
    assert "4 open tab(s)" in chat.last()["content"]

    chat.say("close the tab containing flights")
    assert chat.plan()["op"] == "list_tabs"  # always against a fresh list
    chat.pc({"tabs": TABS})
    p = chat.plan()
    assert p["op"] == "close_tab" and p["args"] == {"tab_id": 13}
    chat.pc(
        {
            "verified": True,
            "closed": [TABS[2]],
            "not_closed": [],
            "tabs": [TABS[0], TABS[1], TABS[3]],
            "replacement_tab_id": None,
        }
    )
    assert 'Closed "Flights to Dubai". 3 tab(s) still open; the browser window stays open.' in chat.last()["content"]
    assert all(json.loads(t.execution_plan)["op"] != "close_window" for t in chat.tasks())

    chat.say("close the youtube tab")  # two match: ask, don't guess
    chat.pc({"tabs": [TABS[0], TABS[1], TABS[3]]})
    assert '2 tabs match "youtube"' in chat.last()["content"]
    ops_before = len(chat.tasks())
    chat.say("close tab 2")  # numbers from the list just shown, kept as the tab's id
    chat.pc({"tabs": [TABS[0], TABS[1], TABS[3]]})
    assert chat.plan()["op"] == "close_tab" and chat.plan()["args"] == {"tab_id": 14}
    assert len(chat.tasks()) == ops_before + 2

    chat.say("close this tab")
    chat.pc({"tabs": TABS})
    assert chat.plan()["args"] == {"tab_id": 12}  # the active one


def test_close_duplicates_switch_and_reopen(chat):
    connect(chat)
    chat.say("close all duplicate tabs")
    chat.pc({"tabs": TABS})
    assert chat.plan()["op"] == "close_tab" and chat.plan()["args"] == {"tab_id": 14}  # the later copy; the first stays
    chat.pc({"verified": True, "closed": [TABS[3]], "tabs": TABS[:3]})

    chat.say("switch to gmail")
    chat.pc({"tabs": TABS[:3]})
    assert chat.plan()["op"] == "focus_tab" and chat.plan()["args"] == {"tab_id": 11}

    chat.say("reopen the last closed tab")
    assert chat.plan()["op"] == "restore_closed_tab"

    chat.say("open github in a new tab")
    assert chat.plan()["op"] == "new_tab" and chat.plan()["args"]["url"] == "https://github.com"


def test_keep_one_close_others_needs_yes(chat):
    connect(chat)
    chat.say("keep gmail open and close the other tabs")
    chat.pc({"tabs": TABS})
    assert "This would close 3 tab(s) and keep Inbox" in chat.last()["content"]
    n = len(chat.tasks())
    chat.say("yes")
    p = chat.plan()
    assert len(chat.tasks()) == n + 1 and p["op"] == "close_tabs" and sorted(p["args"]["tab_ids"]) == [12, 13, 14]


def test_typed_text_warning_then_force(chat):
    connect(chat)
    chat.say("close the flights tab")
    chat.pc({"tabs": TABS})
    chat.pc({"code": "unsaved_input", "error": "Text has been typed", "tabs": [TABS[2]]}, ok=False)
    assert "Close it anyway?" in chat.last()["content"]
    chat.say("yes")
    assert chat.plan()["op"] == "close_tab" and chat.plan()["args"] == {"tab_id": 13, "force": True}


def test_window_controls_are_separate_actions(chat):
    connect(chat)
    for text, action, state in (
        ("minimize the browser", "minimize", "minimized"),
        ("restore the browser window", "restore", "normal"),
        ("maximize the browser window", "maximize", "maximized"),
        ("make the browser full screen", "fullscreen", "fullscreen"),
    ):
        chat.say(text)
        p = chat.plan()
        assert p["op"] == "window" and p["args"]["action"] == action and p["action"] == "window"
        chat.pc({"verified": True, "state": state, "previous_state": "maximized", "window_id": 1, "tab_count": 4})
        assert "(checked)" in chat.last()["content"] and "4 tab(s) are untouched" in chat.last()["content"]
    chat.say("exit full screen")
    p = chat.plan()
    assert p["args"] == {"action": "exit_fullscreen", "previous_state": "maximized"}  # back to how it was

    chat.say("make the video full screen")  # the player, sent as a real key press by the extension (Phase 11)
    assert chat.plan()["op"] == "media" and chat.plan()["args"]["action"] == "fullscreen"

    chat.say("close the browser window")
    assert chat.plan()["op"] == "get_window_state"
    chat.pc({"window_id": 1, "state": "maximized", "tab_count": 4})
    assert "closes the whole browser window with its **4 tab(s)**" in chat.last()["content"]
    chat.say("yes")
    p = chat.plan()
    assert p["op"] == "close_window" and p["args"] == {"window_id": 1} and p["action"] == "close_window"


def test_window_state_not_applied_is_reported(chat):
    connect(chat)
    chat.say("make the browser full screen")
    chat.pc(
        {
            "code": "not_applied",
            "error": 'The browser reported the window as "normal" instead of "fullscreen".',
            "verified": False,
        },
        ok=False,
    )
    assert 'instead of "fullscreen"' in chat.last()["content"]


def test_workflow_runs_steps_in_order_and_pauses_on_failure(chat):
    connect(chat)
    chat.say(
        "search the web for 20 AI writing tools, open the first three in separate tabs, close the old YouTube tab, and make the browser full screen"
    )
    plan_msg = [m for m in chat.messages() if "**Plan — 4 steps**" in m["content"]]
    assert plan_msg
    p = chat.plan()
    assert p["op"] == "web_search" and p["args"]["max"] == 20 and p["args"]["query"] == "AI writing tools"
    chat.pc(
        {
            "engine": "google",
            "query": "AI writing tools",
            "url": "https://www.google.com/search?q=x",
            "results": web_results(20),
        }
    )
    for n in (1, 2, 3):
        assert chat.plan()["op"] == "new_tab", [(json.loads(t.execution_plan)["op"], t.status) for t in chat.tasks()]
        chat.pc({"url": chat.plan()["args"]["url"], "title": f"Tool {n}", "tab_id": 100 + n})
    assert chat.plan()["op"] == "list_tabs"  # step 3 starts only after all three tabs were opened
    chat.pc({"tabs": [TABS[0], TABS[1]]})
    assert chat.plan()["op"] == "close_tab" and chat.plan()["args"] == {"tab_id": 12}
    chat.pc({"verified": True, "closed": [TABS[1]], "tabs": [TABS[0]]})
    assert chat.plan()["op"] == "window" and chat.plan()["args"]["action"] == "fullscreen"
    chat.pc({"verified": True, "state": "fullscreen", "previous_state": "normal", "window_id": 1, "tab_count": 4})
    assert "All steps done" in chat.last()["content"] and chat.last()["content"].count("✓") == 4


def test_workflow_pause_continue_cancel(chat):
    connect(chat)
    chat.say("open youtube and then make the browser full screen")
    assert chat.plan()["op"] == "navigate"
    chat.pc({"code": "timeout", "error": "The page did not finish loading in time."}, ok=False)
    assert "Paused at step 1" in chat.last()["content"]
    chat.say("continue")
    assert chat.plan()["op"] == "navigate"  # the failed step again
    chat.pc({"url": "https://www.youtube.com/", "title": "YouTube", "tab_id": 12})
    assert chat.plan()["op"] == "window"
    chat.say("cancel the workflow")
    assert "Stopped. 1 of 2 step(s) were done." in chat.last()["content"]


def test_plain_queries_with_commas_are_not_split(chat):
    connect(chat)
    chat.say("search for hotels in lahore, pakistan")
    assert chat.plan()["args"]["query"] == "hotels in lahore, pakistan"
    assert not [m for m in chat.messages() if "**Plan" in m["content"]]


def test_flight_needs_a_date_and_cheapest_is_honest(chat):
    connect(chat)
    chat.say("find flights from Lahore to Karachi")
    assert "On which date" in chat.last()["content"]
    chat.say("find flights from Lahore to Dubai tomorrow")
    p = chat.plan()
    assert p["args"]["engine"] == "flights" and "Lahore to Dubai" in p["args"]["query"]
    chat.pc(
        {
            "engine": "flights",
            "query": p["args"]["query"],
            "url": "https://www.google.com/travel/flights?q=x",
            "results": [
                {
                    "price": 95000,
                    "currency": "PKR",
                    "airline": "PIA",
                    "stops": 0,
                    "duration": "3 hr",
                    "summary": "PIA nonstop",
                    "url": "https://www.google.com/travel/flights?q=x#1",
                },
                {
                    "price": 81000,
                    "currency": "PKR",
                    "airline": "flydubai",
                    "stops": 1,
                    "duration": "6 hr",
                    "summary": "flydubai 1 stop",
                    "url": "https://www.google.com/travel/flights?q=x#2",
                },
            ],
        }
    )
    assert "Nothing is bought or booked without you" in chat.last()["content"]
    chat.say("open the cheapest option")
    assert chat.plan()["op"] == "navigate" and chat.plan()["args"]["url"].endswith("#2")


def test_sensitive_click_needs_yes(chat):
    connect(chat)
    chat.say("click Book now")
    assert chat.plan()["op"] == "snapshot"
    chat.pc(
        {
            "url": "https://airline.example/checkout",
            "title": "Checkout",
            "elements": [{"ref": "nd-4", "role": "button", "name": "Book now", "tag": "button"}],
        }
    )
    assert "I won't click it unless you say **yes, click it**" in chat.last()["content"]
    n = len(chat.tasks())
    chat.say("yes, click it")
    assert len(chat.tasks()) == n + 1 and chat.plan()["op"] == "click" and chat.plan()["args"] == {"ref": "nd-4"}


def test_session_unavailable_and_switch_disconnect(chat):
    connect(chat)
    chat.say("open youtube")
    chat.pc({"code": "session_unavailable", "error": "not connected"}, ok=False)
    assert "is not connected right now" in chat.last()["content"] and "switch browser" in chat.last()["content"]
    chat.say("disconnect the browser session")
    assert "no longer uses" in chat.last()["content"]
    n = len(chat.tasks())
    chat.say("close the youtube tab")
    assert len(chat.tasks()) == n  # not driven any more


def test_screenshot_only_a_file_reference(chat):
    connect(chat)
    chat.say("take a screenshot")
    chat.pc({"file_id": "f1", "file_name": "browser.jpg", "url": "https://x.example", "title": "X"})
    m = chat.meta()
    assert m["kind"] == "browser_screenshot" and m["file_id"] == "f1" and "image_base64" not in json.dumps(m)


def test_registry_browser_tools_are_validated_and_separate():
    from app.tools import registry
    from app.tools.registry import ToolError

    ctx = {"browser_install_id": "i-work"}
    label, plan = registry.build("browser.close_tab", {"tab_id": 5}, ctx)
    assert plan["op"] == "close_tab" and plan["agent_type"] == "browser_op" and plan["install_id"] == "i-work"
    assert (
        registry.build("browser.close_window", {"window_id": 3}, ctx)[1]["op"] == "close_window"
    )  # a different action
    assert registry.build("browser.close_window", {"window_id": 3}, ctx)[1]["registry_risk"] == "dangerous"
    assert registry.build("browser.toggle_fullscreen", {"enabled": "false"}, ctx)[1]["args"] == {
        "action": "exit_fullscreen"
    }
    assert registry.build("browser.maximize_window", {}, ctx)[1]["args"] == {"action": "maximize"}
    assert registry.build("browser.web_search", {"query": "ai tools"}, ctx)[1]["args"] == {
        "engine": "google",
        "query": "ai tools",
        "max": 20,
    }
    for name, args, code in (
        ("browser.close_tab", {"tab_id": "abc"}, "INVALID_ARGUMENTS"),
        ("browser.navigate_tab", {"url": "file:///C:/Windows"}, "INVALID_ARGUMENTS"),
        ("browser.navigate_tab", {"url": "javascript:alert(1)"}, "INVALID_ARGUMENTS"),
        ("browser.web_search", {"query": "x", "engine": "bing"}, "INVALID_ARGUMENTS"),
    ):
        with pytest.raises(ToolError) as e:
            registry.build(name, args, ctx)
        assert e.value.code == code
    with pytest.raises(ToolError) as e:
        registry.build("browser.list_tabs", {}, {})  # no profile chosen in the chat
    assert e.value.code == "SELECTION_REQUIRED"


# ---------------------------------------------------------------- Phase 11: the rest of the player


def _media_state(**kw):
    return {
        "title": "lofi beats",
        "channel": "Lofi Girl",
        "playing": True,
        "volume": 60,
        "muted": False,
        "time": 90,
        "duration": 3600,
        "speed": 1,
        "fullscreen": False,
        "theatre": False,
        "captions": False,
        "ad": False,
        "can_skip_ad": False,
        "site": "youtube.com",
        **kw,
    }


@pytest.mark.parametrize(
    "text,action,value",
    [
        ("skip the ad", "skip_ad", None),
        ("skip ad", "skip_ad", None),
        ("theatre mode", "theatre", None),
        ("theater mode", "theatre", None),
        ("captions", "captions", None),
        ("turn on subtitles", "captions", None),
        ("previous video", "previous", None),
        ("forward 30 seconds", "seek_forward", 30),
        ("skip ahead", "seek_forward", 10),
        ("rewind 15 seconds", "seek_back", 15),
        ("rewind", "seek_back", 10),
        ("speed 1.5x", "speed", 1.5),
        ("set speed to 2", "speed", 2.0),
        ("double speed", "speed", 2.0),
        ("normal speed", "speed", 1.0),
        ("play at 0.5x", "speed", 0.5),
        ("quality 720p", "quality", "720"),
        ("set quality to 1080", "quality", "1080"),
        ("change resolution to auto", "quality", "auto"),
        ("play in highest quality", "quality", "highest"),
        ("quality to best", "quality", "highest"),
        ("full screen the video", "fullscreen", None),
        ("exit full screen", "exit_fullscreen", None),
    ],
)
def test_player_commands_become_media_steps(chat, text, action, value):
    connect(chat)
    chat.say(text)
    p = chat.plan()
    assert p["op"] == ("media" if action != "exit_fullscreen" or True else p["op"]), p
    assert p["args"]["action"] == action, p
    if value is not None:
        assert p["args"]["value"] == value


def test_fullscreen_means_the_video_on_a_video_page_and_the_window_otherwise(chat):
    connect(chat)  # the page in this chat is a YouTube watch page
    chat.say("full screen")
    assert chat.plan()["op"] == "media" and chat.plan()["args"]["action"] == "fullscreen"
    chat.say("make the browser full screen")
    assert chat.plan()["op"] == "window"  # said "browser": the window, as before


def test_media_result_is_the_now_playing_card_with_buttons(chat):
    connect(chat)
    chat.say("theatre mode")
    chat.pc({"action": "theatre", "verified": True, "state": _media_state(theatre=True)})
    meta = chat.meta()
    assert meta["kind"] == "browser_media" and meta["state"]["theatre"] is True
    assert {b["action"] for b in meta["actions"]} >= {
        "toggle",
        "seek_back",
        "seek_forward",
        "mute",
        "fullscreen",
        "skip_ad",
    }
    assert "Theatre mode" in chat.last()["content"] and "lofi beats" in chat.last()["content"]
    chat.say("pause")
    chat.pc({"action": "pause", "verified": False, "state": _media_state(playing=True)})
    assert "did not change as expected" in chat.last()["content"]


def test_skip_ad_when_there_is_nothing_to_skip_says_so(chat):
    connect(chat)
    chat.say("skip ad")
    chat.pc(
        {
            "action": "skip_ad",
            "verified": True,
            "skipped": False,
            "message": "There is no ad playing.",
            "state": _media_state(),
        }
    )
    assert chat.last()["content"] == "There is no ad playing."


def test_like_and_subscribe_ask_first_and_then_run(chat):
    connect(chat)
    n = len(chat.tasks())
    chat.say("like this video")
    assert len(chat.tasks()) == n and "Say **yes**" in chat.last()["content"]  # nothing sent yet
    chat.say("yes")
    assert chat.plan()["op"] == "media" and chat.plan()["args"] == {"action": "like"}
    chat.pc({"action": "like", "verified": True, "state": _media_state()})
    assert "Liked" in chat.last()["content"]
    chat.say("subscribe")
    assert "Say **yes**" in chat.last()["content"]
    chat.say("no thanks")
    assert chat.plan()["args"] == {"action": "like"}  # still the earlier step: subscribe never ran


def test_play_on_youtube_searches_then_opens_and_plays_the_first_result(chat):
    connect(chat)
    chat.say("play lofi music on youtube")
    p = chat.plan()
    assert p["op"] == "web_search" and p["args"]["engine"] == "youtube" and p["args"]["query"] == "lofi music"
    items = [
        {
            "n": 1,
            "title": "lofi hip hop radio",
            "url": "https://www.youtube.com/watch?v=one",
            "domain": "youtube.com",
            "channel": "Lofi Girl",
            "duration": "LIVE",
        },
        {
            "n": 2,
            "title": "lofi mix",
            "url": "https://www.youtube.com/watch?v=two",
            "domain": "youtube.com",
            "channel": "x",
            "duration": "1:00:00",
        },
    ]
    chat.pc(
        {
            "engine": "youtube",
            "query": "lofi music",
            "url": "https://www.youtube.com/results?search_query=lofi+music",
            "results": items,
        }
    )
    p = chat.plan()
    assert p["op"] == "navigate" and p["args"]["url"].endswith("watch?v=one")  # the first result, without asking again
    chat.pc({"url": "https://www.youtube.com/watch?v=one", "title": "lofi hip hop radio - YouTube", "tab_id": 12})
    p = chat.plan()
    assert p["op"] == "media" and p["args"]["action"] == "play"


def test_open_youtube_and_play_form(chat):
    connect(chat)
    chat.say("open youtube and play arijit singh")
    assert chat.plan()["op"] == "web_search" and chat.plan()["args"]["query"] == "arijit singh"
