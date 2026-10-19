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


@pytest.fixture(scope="module")
def site():
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(FIXTURES))
    handler.log_message = lambda *a: None
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{srv.server_address[1]}"
    srv.shutdown()


@pytest.fixture(scope="module")
def ext():
    port, profile = _port(), tempfile.mkdtemp(prefix="nd-ext-")
    proc = subprocess.Popen([CHROME, "--headless=new", f"--remote-debugging-port={port}", f"--user-data-dir={profile}",
                             "--enable-unsafe-extension-debugging", "--no-first-run", "--window-size=1200,800", "about:blank"],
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
                                                  "awaitPromise": True, "returnByValue": True}, timeout=150, session=wsid)
            if r.get("exceptionDetails"):
                raise AssertionError(r["exceptionDetails"])
            return r["result"]["value"]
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
