"""The NeuroDesk Browser Agent extension itself, loaded into a real Chrome: tabs, windows and search run through the
extension's own handler (the same one the agent bridge calls), against local test pages.

Chrome no longer accepts --load-extension, so the extension is loaded with DevTools' Extensions.loadUnpacked
(needs --enable-unsafe-extension-debugging, a throwaway profile only)."""
import functools
import http.server
import json
import os
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

import pytest
from websockets.sync.client import connect

ROOT = Path(__file__).resolve().parents[2]
EXT = ROOT / "neurodesk_browser_extension"
FIXTURES = Path(__file__).parent / "fixtures"
CHROME = r"C:\Program Files\Google\Chrome\Application\chrome.exe"

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="Chrome is needed for these tests")


def _port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Cdp:
    def __init__(self, url):
        self.ws, self.n = connect(url, max_size=None, open_timeout=20), 0

    def send(self, method, params=None, timeout=60, session=None):
        self.n += 1
        self.ws.send(json.dumps({"id": self.n, "method": method, "params": params or {}, **({"sessionId": session} if session else {})}))
        while True:
            msg = json.loads(self.ws.recv(timeout=timeout))
            if msg.get("id") == self.n:
                if "error" in msg:
                    raise AssertionError(msg["error"])
                return msg["result"]


class _RangeHandler(http.server.SimpleHTTPRequestHandler):
    """A file server that answers byte ranges, which Chrome needs to seek inside audio and video."""

    def do_GET(self):
        rng = self.headers.get("Range")
        path = Path(self.translate_path(self.path))
        if rng and rng.startswith("bytes=") and path.is_file():
            data = path.read_bytes()
            start, _, end = rng[6:].partition("-")
            a = int(start or 0)
            b = int(end) if end else len(data) - 1
            chunk = data[a:b + 1]
            self.send_response(206)
            self.send_header("Content-Type", self.guess_type(str(path)))
            self.send_header("Content-Range", f"bytes {a}-{a + len(chunk) - 1}/{len(data)}")
            self.send_header("Content-Length", str(len(chunk)))
            self.send_header("Accept-Ranges", "bytes")
            self.end_headers()
            self.wfile.write(chunk)
            return
        super().do_GET()

    def end_headers(self):
        self.send_header("Accept-Ranges", "bytes")
        super().end_headers()


@pytest.fixture(scope="module")
def site():
    handler = functools.partial(_RangeHandler, directory=str(FIXTURES))
    handler.log_message = lambda *a: None
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{srv.server_address[1]}"
    srv.shutdown()


@pytest.fixture(scope="module")
def ext():
    port, profile = _port(), tempfile.mkdtemp(prefix="nd-ext-")
    proc = subprocess.Popen([CHROME, "--headless=new", f"--remote-debugging-port={port}", f"--user-data-dir={profile}",
                             "--enable-unsafe-extension-debugging", "--autoplay-policy=no-user-gesture-required", "--no-first-run", "--window-size=1200,800", "about:blank"],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(50):
            try:
                ver = json.load(urllib.request.urlopen(f"http://127.0.0.1:{port}/json/version", timeout=1))
                break
            except OSError:
                time.sleep(0.2)
        browser = Cdp(ver["webSocketDebuggerUrl"])
        ext_id = browser.send("Extensions.loadUnpacked", {"path": str(EXT)})["id"]
        # An MV3 worker sleeps when idle: open the extension's own options page, which messages it awake.
        opt = browser.send("Target.createTarget", {"url": f"chrome-extension://{ext_id}/options.html"})["targetId"]
        osid = browser.send("Target.attachToTarget", {"targetId": opt, "flatten": True})["sessionId"]
        sw = None
        for _ in range(60):
            browser.send("Runtime.evaluate", {"expression": "chrome.runtime.sendMessage({type: 'ping'}).catch(() => 0)", "awaitPromise": True}, session=osid)
            sw = next((t for t in browser.send("Target.getTargets")["targetInfos"]
                       if t["type"] == "service_worker" and ext_id in t["url"]), None)
            if sw:
                break
            time.sleep(0.25)
        assert sw, "the extension's service worker did not start"
        wsid = browser.send("Target.attachToTarget", {"targetId": sw["targetId"], "flatten": True})["sessionId"]
        browser.send("Target.closeTarget", {"targetId": opt})
        time.sleep(0.5)  # let the closed options tab go before tests look for the active tab
        for _ in range(40):  # the worker's module may still be loading
            ready = browser.send("Runtime.evaluate", {"expression": "typeof neurodeskHandle"}, session=wsid)["result"].get("value")
            if ready == "function":
                break
            time.sleep(0.25)

        def call(op, **args):
            r = browser.send("Runtime.evaluate", {"expression": f"neurodeskHandle({json.dumps(op)}, {json.dumps(args)})",
                                                  "awaitPromise": True, "returnByValue": True}, timeout=call.timeout, session=wsid)
            if r.get("exceptionDetails"):
                raise AssertionError(r["exceptionDetails"])
            return r["result"]["value"]
        call.timeout = 150  # a test that visits slow public sites lowers it
        yield call
    finally:
        proc.kill()
        proc.wait(timeout=10)
        shutil.rmtree(profile, ignore_errors=True)


def _urls(call):
    return [t["url"] for t in call("list_tabs")["tabs"]]


def test_tabs_open_list_switch_and_close_one(ext, site):
    a = ext("new_tab", url=f"{site}/browser_test_page.html?a")
    b = ext("new_tab", url=f"{site}/browser_test_page.html?b")
    c = ext("new_tab", url=f"{site}/browser_test_page.html?c")
    assert a["ok"] and b["ok"] and c["ok"]
    windows_before = ext("list_windows")["windows"]
    tabs = ext("list_tabs")["tabs"]
    assert all({"tab_id", "window_id", "url", "title", "active", "pinned"} <= t.keys() for t in tabs)
    assert ext("focus_tab", tab_id=a["tab_id"])["active"]

    r = ext("close_tab", tab_id=b["tab_id"])
    assert r["ok"] and r["verified"] and r["not_closed"] == []
    urls = _urls(ext)
    assert f"{site}/browser_test_page.html?b" not in urls
    assert f"{site}/browser_test_page.html?a" in urls and f"{site}/browser_test_page.html?c" in urls  # the others stay
    assert [w["window_id"] for w in ext("list_windows")["windows"]] == [w["window_id"] for w in windows_before]  # window stays

    r = ext("close_tabs", tab_ids=[a["tab_id"], c["tab_id"]])
    assert r["ok"] and len(r["closed"]) == 2


def test_closing_the_last_tab_keeps_the_window(ext, site):
    win = ext("list_windows")["windows"][0]["window_id"]
    for t in ext("list_tabs")["tabs"][1:]:
        ext("close_tab", tab_id=t["tab_id"])
    last = ext("list_tabs")["tabs"]
    assert len(last) == 1
    r = ext("close_tab", tab_id=last[0]["tab_id"])
    assert r["ok"] and r["replacement_tab_id"]  # a new tab first, so the window does not close with its last tab
    assert [w["window_id"] for w in ext("list_windows")["windows"]] == [win]


def test_typed_text_warns_before_closing(ext, site):
    t = ext("new_tab", url=f"{site}/browser_test_page.html?form")
    snap = ext("snapshot", tab_id=t["tab_id"])
    field = next(e for e in snap["elements"] if e.get("name") == "Note")
    assert ext("type", tab_id=t["tab_id"], ref=field["ref"], text="half written note")["ok"]
    r = ext("close_tab", tab_id=t["tab_id"])
    assert not r["ok"] and r["code"] == "unsaved_input"
    assert t["tab_id"] in [x["tab_id"] for x in ext("list_tabs")["tabs"]]  # still open
    assert ext("close_tab", tab_id=t["tab_id"], force=True)["ok"]


def test_pin_duplicate_and_reopen_closed(ext, site):
    t = ext("new_tab", url=f"{site}/browser_test_page.html?pin")
    assert ext("pin_tab", tab_id=t["tab_id"])["pinned"]
    assert not ext("unpin_tab", tab_id=t["tab_id"])["pinned"]
    d = ext("duplicate_tab", tab_id=t["tab_id"])
    assert d["ok"] and d["tab_id"] != t["tab_id"]
    ext("close_tab", tab_id=d["tab_id"], force=True)
    r = ext("restore_closed_tab")
    assert r["ok"] and "browser_test_page.html?pin" in r["url"]


def test_window_states_are_separate_actions(ext, site):
    ext("new_tab", url=f"{site}/browser_test_page.html?win")
    tabs_before = len(ext("list_tabs")["tabs"])
    results = {}
    for action in ("maximize", "fullscreen", "exit_fullscreen", "minimize", "restore"):
        r = ext("window", action=action, previous_state=results.get("fullscreen", {}).get("previous_state"))
        results[action] = r
        assert r["ok"] and r["verified"], (action, r)
    assert results["fullscreen"]["state"] == "fullscreen"
    assert results["exit_fullscreen"]["state"] == "maximized"  # back to what it was before full screen
    assert results["minimize"]["state"] == "minimized" and results["restore"]["state"] == "normal"
    assert len(ext("list_tabs")["tabs"]) == tabs_before  # no window action closes or opens tabs
    assert ext("window", action="explode")["code"] == "bad_args"


def test_close_window_closes_only_that_window(ext, site):
    keep = {w["window_id"] for w in ext("list_windows")["windows"]}
    other = ext("new_tab", url=f"{site}/browser_test_page.html?other", new_window=True)
    assert other["ok"] and other["window_id"] not in keep
    ext("new_tab", url=f"{site}/browser_test_page.html?other2")  # a second tab in the new window
    tabs_kept = [t["tab_id"] for t in ext("list_tabs")["tabs"] if t["window_id"] in keep]
    r = ext("close_window", window_id=other["window_id"])
    assert r["ok"] and r["verified"] and r["closed_tab_count"] == 2
    assert {w["window_id"] for w in ext("list_windows")["windows"]} == keep  # the other window is untouched
    assert [t["tab_id"] for t in ext("list_tabs")["tabs"]] == tabs_kept
    assert ext("close_window", window_id=999999)["code"] == "no_window"


def test_refuses_non_web_addresses(ext):
    assert ext("new_tab", url="file:///C:/Windows/win.ini")["code"] == "bad_url"
    assert ext("navigate", url="javascript:alert(1)")["code"] == "bad_url"


@pytest.mark.skipif(not os.environ.get("NEURODESK_LIVE"), reason="live web test: set NEURODESK_LIVE=1 (uses the internet)")
def test_live_web_search_up_to_20(ext):
    r = ext("web_search", engine="google", query="AI video generation tools", max=20)
    # Google often shows a CAPTCHA to a fresh headless browser; the extension then tries DuckDuckGo (it never solves one).
    # If both challenge it, nothing can be checked here: that is reported as a skip, not a pass.
    if r.get("source_engine") == "duckduckgo":
        assert r["fallback_reason"] == "captcha"
    elif r.get("guard", {}).get("captcha") and not r.get("results"):
        pytest.skip("both search engines showed a CAPTCHA to this headless browser; run with a real profile")
    assert r["ok"], r
    assert len(r["results"]) >= 10, r
    assert all(x["url"].startswith("http") and x["title"] for x in r["results"])
    assert len({x["url"] for x in r["results"]}) == len(r["results"])  # no repeats across pages
    print(r.get("source_engine"), len(r["results"]), [x["domain"] for x in r["results"]])


# ---------------------------------------------------------------- forms (form_ops.js) on a local test form

def _form(ext, site):
    r = ext("navigate", url=f"{site}/form_test_page.html")
    assert r["ok"]
    return ext("form_schema", tab_id=r["tab_id"]), r["tab_id"]


def test_form_schema_reads_every_kind_of_field(ext, site):
    s, _ = _form(ext, site)
    by = {f["key"]: f for f in s["fields"]}
    assert s["title"] == "Job Application" and s["has_submit"] and not s["captcha"]
    assert by["full_name"]["required"] and by["full_name"]["label"].startswith("Full name") and by["full_name"]["section"] == "About you"
    assert by["email"]["type"] == "email" and by["dob"]["type"] == "date" and by["phone"]["pattern"]
    assert by["position"]["type"] == "select" and by["position"]["options"] == ["Flutter Developer", "QA Engineer"]
    assert by["work_type"]["type"] == "radio" and by["work_type"]["options"] == ["Remote", "On-site"]
    assert by["skills"]["type"] == "checkbox_group" and by["skills"]["options"] == ["Dart", "Python", "SQL"]
    assert by["cv"]["type"] == "file" and by["cv"]["accept"] == ".pdf" and by["cv"]["required"]
    assert by["cover_letter"]["max_length"] == 500
    assert by["password"]["sensitive"]
    aria = next(f for f in s["fields"] if f["control"] == "aria")
    assert aria["type"] == "radio" and aria["options"] == ["LinkedIn", "A friend"]


def test_form_fill_reads_back_and_never_submits(ext, site):
    s, tab = _form(ext, site)
    aria = next(f["key"] for f in s["fields"] if f["control"] == "aria")
    r = ext("form_fill", tab_id=tab, values={"full_name": "Zain Ul Abidin", "email": "zain@example.com", "dob": "2002-05-14",
                                            "position": "Flutter Developer", "work_type": "Remote", "skills": ["Dart", "SQL"],
                                            "agree": True, aria: "A friend", "password": "secret", "cover_letter": "Hello"})
    res = r["results"]
    assert all(res[k]["ok"] for k in ("full_name", "email", "dob", "position", "work_type", "skills", "agree", "cover_letter", aria)), res
    assert res["skills"]["value"] == ["Dart", "SQL"] and res["position"]["value"] == "Flutter Developer"
    assert res["password"]["code"] == "sensitive_field"
    after = {f["key"]: f for f in ext("form_schema", tab_id=tab)["fields"]}
    assert after["full_name"]["value"] == "Zain Ul Abidin" and after["work_type"]["value"] == "Remote" and after["password"]["value"] == ""
    assert ext("form_result", tab_id=tab)["confirmed"] is False  # still the form, nothing sent


def test_form_attach_and_submit_after_fill(ext, site):
    import base64
    s, tab = _form(ext, site)
    ext("form_fill", tab_id=tab, values={"full_name": "Zain", "email": "zain@example.com", "position": "QA Engineer", "agree": True})
    pdf = base64.b64encode(b"%PDF-1.4 test cv").decode()
    a = ext("form_attach", tab_id=tab, key="cv", files=[{"name": "CV.pdf", "mime": "application/pdf", "b64": pdf}])
    assert a["ok"] and a["files"] == [{"name": "CV.pdf", "size": 16}]
    r = ext("form_nav", tab_id=tab, which="submit")
    assert r["ok"] and r["confirmed"] and r["reference"] == "APP-48213"


def test_form_submit_with_missing_required_is_not_confirmed(ext, site):
    _, tab = _form(ext, site)
    r = ext("form_nav", tab_id=tab, which="submit")
    assert r["ok"] and not r["confirmed"] and r["still_has_submit"]


def test_custom_dropdown_and_split_date(ext, site):
    r = ext("navigate", url=f"{site}/form_test_custom.html")
    tab = r["tab_id"]
    s = ext("form_schema", tab_id=tab)
    by = {f["key"]: f for f in s["fields"]}
    city = next(f for f in s["fields"] if f["type"] == "listbox")
    date = next(f for f in s["fields"] if f["control"] == "split_date")
    assert city["options"] == ["Lahore", "Karachi"] and city["value"] == "" and city["required"] and "unsupported" not in city
    assert date["type"] == "date" and date["label"] == "Arrival date" and date["value"] == ""
    p = ext("form_pick", tab_id=tab, key=city["key"], value="Karachi")
    assert p["ok"] and p["value"] == "Karachi"
    bad = ext("form_pick", tab_id=tab, key=city["key"], value="Atlantis")
    assert not bad["ok"] and bad["code"] == "no_option" and "Lahore" in bad["error"]
    f = ext("form_fill", tab_id=tab, values={date["key"]: "2026-11-05"})["results"][date["key"]]
    assert f["ok"] and f["value"] == "2026-11-05"
    after = {x["key"]: x for x in ext("form_schema", tab_id=tab)["fields"]}
    assert after[city["key"]]["value"] == "Karachi" and after[date["key"]]["value"] == "2026-11-05"
    assert ext("form_fill", tab_id=tab, values={date["key"]: "05/11/2026"})["results"][date["key"]]["code"] == "bad_date"


# ---------------------------------------------------------------- Phase 11: media on a plain HTML5 player

def _media(ext, tab, action, value=None):
    return ext("media", tab_id=tab, action=action, **({"value": value} if value is not None else {}))


def test_media_controls_on_a_plain_html5_player(ext, site):
    t = ext("new_tab", url=f"{site}/media_test_page.html")
    assert t["ok"]
    tab = t["tab_id"]
    r = _media(ext, tab, "play")
    assert r["ok"] and r["verified"] and r["state"]["playing"], r
    assert _media(ext, tab, "pause")["state"]["playing"] is False
    assert _media(ext, tab, "toggle")["state"]["playing"] is True          # toggle: pause <-> play
    assert _media(ext, tab, "mute")["state"]["muted"] is True
    assert _media(ext, tab, "unmute")["state"]["muted"] is False
    assert _media(ext, tab, "volume", 30)["state"]["volume"] == 30
    r = _media(ext, tab, "seek", 8)
    assert abs(r["state"]["time"] - 8) <= 2
    r = _media(ext, tab, "seek_forward", 4)
    assert 11 <= r["state"]["time"] <= 15
    r = _media(ext, tab, "seek_back", 6)
    assert r["state"]["time"] < 11
    r = _media(ext, tab, "speed", 1.5)
    assert r["ok"] and r["verified"] and r["state"]["speed"] == 1.5
    assert _media(ext, tab, "speed", 9)["state"]["speed"] == 2               # held to a sane range
    s = _media(ext, tab, "state")["state"]
    assert {"title", "playing", "volume", "muted", "time", "duration", "speed", "fullscreen", "ad", "site"} <= s.keys() and s["duration"] == 20
    assert _media(ext, tab, "skip_ad")["code"] == "unsupported"              # YouTube only
    assert _media(ext, tab, "like")["code"] == "unsupported"
    assert _media(ext, tab, "dance")["code"] == "bad_args"
    ext("close_tab", tab_id=tab)


def test_youtube_quality_menu(ext, site):
    """Settings > Quality > the wanted line, on a page that has the player's menu markup (the real site needs a sign-in-free video, so this is offline)."""
    t = ext("new_tab", url=f"{site}/yt_quality_page.html")
    tab = t["tab_id"]
    r = _media(ext, tab, "quality", "720")
    assert r["ok"] and r["chosen"].startswith("720p"), r
    assert "720p" in ext("extract_text", tab_id=tab)["text"]
    r = _media(ext, tab, "quality", "highest")
    assert r["ok"] and r["chosen"].startswith("1080p"), r
    assert _media(ext, tab, "quality", "lowest")["chosen"].startswith("360p")
    bad = _media(ext, tab, "quality", "144")
    assert not bad["ok"] and bad["code"] == "not_available" and "720p" in bad["error"], bad
    ext("close_tab", tab_id=tab)


def test_media_on_a_page_without_a_player(ext, site):
    t = ext("new_tab", url=f"{site}/form_test_page.html")
    assert _media(ext, t["tab_id"], "play")["code"] == "no_media"
    ext("close_tab", tab_id=t["tab_id"])


def test_fullscreen_uses_a_real_input_event(ext, site):
    """A script cannot enter full screen without a user gesture; the extension sends a real double-click through the browser's
    debugger interface for that one action, then detaches. The page records whether the click was a trusted event."""
    t = ext("new_tab", url=f"{site}/media_test_page.html")
    tab = t["tab_id"]
    r = _media(ext, tab, "fullscreen")
    assert r["ok"] or r.get("code") not in ("debugger_refused",), r        # the debugger interface accepted the input
    text = ext("extract_text", tab_id=tab)["text"]
    assert "dblclick trusted=true" in text, text                           # a real gesture reached the page
    if r.get("verified"):                                                   # headless Chrome may not enter full screen at all
        assert r["state"]["fullscreen"] is True
        assert _media(ext, tab, "exit_fullscreen")["state"]["fullscreen"] is False
    ext("close_tab", tab_id=tab)


def test_live_youtube_player(ext):
    """The YouTube adapter on the real site (needs internet): state, pause/play, speed, captions and theatre mode (a real key press)."""
    t = ext("new_tab", url="https://www.youtube.com/watch?v=jNQXAC9IVRw")      # a short, stable video
    if not t.get("ok"):
        pytest.skip("YouTube could not be reached: " + str(t.get("error")))
    tab = t["tab_id"]
    s = {}
    for _ in range(20):                                                       # the player takes a moment to start
        r = _media(ext, tab, "state")
        if r.get("ok") and r["state"].get("duration"):
            s = r["state"]
            break
        time.sleep(1)
    if not s:
        pytest.skip("the YouTube player did not start here (consent page, region or network)")
    assert s["site"] == "youtube.com" and "zoo" in s["title"].lower()
    r = _media(ext, tab, "play")
    assert r["ok"], r
    r = _media(ext, tab, "pause")
    assert r["ok"] and r["verified"] and r["state"]["playing"] is False
    r = _media(ext, tab, "speed", 1.5)
    assert r["ok"] and r["state"]["speed"] == 1.5
    r = _media(ext, tab, "skip_ad")                                          # there is no ad: it says so, it does not click anything
    assert r["ok"] and r["skipped"] is False
    r = _media(ext, tab, "theatre")
    assert r["ok"], r
    assert r["verified"], "theatre mode did not change after the real key press: " + json.dumps(r.get("state"))
    ext("close_tab", tab_id=tab)


# ---------------------------------------------------------------- real public forms (internet; nothing is ever submitted)

LIVE_FORMS = [
    "https://demoqa.com/automation-practice-form",
    "https://www.selenium.dev/selenium/web/web-form.html",
    "https://httpbin.org/forms/post",
    "https://testpages.eviltester.com/styled/basic-html-form-test.html",
    "https://practice-automation.com/form-fields/",
    "https://ultimateqa.com/filling-out-forms/",
    "https://qavbox.github.io/demo/signup/",
    "https://www.tutorialspoint.com/selenium/practice/selenium_automation_practice.php",
    "https://formsmarts.com/html-form-example",
    "https://www.w3schools.com/howto/howto_css_contact_form.asp",
    "https://developer.mozilla.org/en-US/docs/Learn_web_development/Extensions/Forms/Your_first_form",
    "https://getbootstrap.com/docs/5.3/forms/overview/",
    "https://www.lambdatest.com/selenium-playground/input-form-demo",
    "https://letcode.in/edit",
    "https://the-internet.herokuapp.com/login",
    "https://the-internet.herokuapp.com/inputs",
    "https://the-internet.herokuapp.com/dropdown",
    "https://the-internet.herokuapp.com/checkboxes",
]
_SAMPLE = {"email": "zain@example.com", "tel": "+923001234567", "number": "3", "date": "2001-03-12", "url": "https://example.com/zain", "textarea": "Hello"}


def test_real_public_forms_are_read_and_filled_without_submitting(ext):
    """Opens real practice forms from the internet, reads their fields, fills each fillable field with a plausible value and reads
    it back. Never submits, never fills passwords. Writes docs/form_live_report.json; sites that cannot be reached are skipped."""
    report, reached = [], 0
    ext.timeout = 45  # a site that does not answer is skipped, it does not stall the run
    for url in LIVE_FORMS:
        try:
            r = ext("navigate", url=url)
        except (TimeoutError, AssertionError) as e:
            report.append({"url": url, "reached": False, "error": "no answer in time: " + type(e).__name__})
            continue
        if not r.get("ok"):
            report.append({"url": url, "reached": False, "error": str(r.get("error"))[:120]})
            continue
        tab = r["tab_id"]
        time.sleep(1.5)
        try:
            s = ext("form_schema", tab_id=tab)
        except (TimeoutError, AssertionError) as e:
            report.append({"url": url, "reached": True, "fields": 0, "error": "form_schema: " + type(e).__name__})
            continue
        fields = [f for f in (s.get("fields") or []) if not f.get("sensitive") and f["type"] != "password" and not f.get("disabled")]
        values = {}
        for f in fields:
            t = f["type"]
            if t in ("select", "radio", "listbox") and f.get("options"):
                values[f["key"]] = next((o for o in f["options"] if o and not str(o).lower().startswith(("select", "choose", "--"))), f["options"][-1])
            elif t == "checkbox_group" and f.get("options"):
                values[f["key"]] = [f["options"][0]]
            elif t == "checkbox":
                values[f["key"]] = True
            elif t in ("text", "textarea", "email", "tel", "number", "date", "url", "search"):
                values[f["key"]] = _SAMPLE.get(t, "Zain Ul Abidin")
        try:
            res = ext("form_fill", tab_id=tab, values=values)["results"] if values else {}
        except (TimeoutError, AssertionError):
            res = {k: {"ok": False, "code": "no_answer"} for k in values}
        ok = sum(1 for v in res.values() if v.get("ok"))
        # "ok" is what the extension says; the read-back is what the page shows: for text-like fields the two must match
        same = sum(1 for k, v in res.items() if v.get("ok") and (not isinstance(values[k], str) or str(v.get("value", "")).strip().lower() == values[k].strip().lower()
                                                               or values[k] in str(v.get("value", ""))))
        failed = {k: (v.get("code") or v.get("error"))[:60] if isinstance(v.get("code") or v.get("error"), str) else "?" for k, v in res.items() if not v.get("ok")}
        report.append({"url": url, "reached": True, "title": (s.get("title") or s.get("page_title") or "")[:60], "fields": len(s.get("fields") or []), "tried": len(values), "filled": ok, "read_back_matches": same,
                       "failed": failed, "login_wall": bool(s.get("login_wall"))})
        reached += 1
        try:
            ext("close_tab", tab_id=tab)
        except (TimeoutError, AssertionError):
            pass
    ext.timeout = 150
    forms = [x for x in report if x.get("reached") and x["fields"]]
    tried, filled = sum(x["tried"] for x in forms), sum(x["filled"] for x in forms)
    matched = sum(x["read_back_matches"] for x in forms)
    summary = {"sites_tried": len(LIVE_FORMS), "sites_reached": reached, "forms_with_fields": len(forms), "fields_tried": tried, "fields_filled": filled,
               "fill_rate": round(filled / tried, 3) if tried else None, "read_back_rate": round(matched / tried, 3) if tried else None}
    out = ROOT / "docs" / "form_live_report.json"
    out.write_text(json.dumps({"summary": summary, "sites": report}, indent=2), encoding="utf-8")
    if reached == 0:
        pytest.skip("no public site could be reached from here")
    assert forms, "no real form with fields was found on any reachable site"
    assert summary["fill_rate"] >= 0.8 and summary["read_back_rate"] >= 0.8, json.dumps(summary)
