"""The extension's page operations (neurodesk_browser_extension/page_ops.js), run in a real headless Chrome against a
controlled local test page, exactly as the extension injects them (each function on its own)."""
import json
import os
import re
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.request
from pathlib import Path

import pytest
from websockets.sync.client import connect

ROOT = Path(__file__).resolve().parents[2]
PAGE_OPS = (ROOT / "neurodesk_browser_extension" / "page_ops.js").read_text(encoding="utf-8")
TEST_PAGE = (Path(__file__).parent / "fixtures" / "browser_test_page.html").resolve().as_uri()
CHROME = next((p for p in (r"C:\Program Files\Google\Chrome\Application\chrome.exe", r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe")
               if os.path.exists(p)), None)

pytestmark = pytest.mark.skipif(CHROME is None, reason="Chrome or Edge is needed for these tests")


def _function_source(name: str) -> str:
    """One function's source, as chrome.scripting.executeScript would inject it."""
    m = re.search(rf"export (async )?function {name}\(", PAGE_OPS)
    assert m, name
    start = m.start() + len("export ")
    depth, i = 0, PAGE_OPS.index("{", start)
    for j in range(i, len(PAGE_OPS)):
        depth += {"{": 1, "}": -1}.get(PAGE_OPS[j], 0)
        if depth == 0:
            return PAGE_OPS[start:j + 1]
    raise AssertionError("unbalanced " + name)


class Page:
    def __init__(self, ws):
        self.ws, self.n = ws, 0

    def send(self, method, params=None):
        self.n += 1
        self.ws.send(json.dumps({"id": self.n, "method": method, "params": params or {}}))
        while True:
            msg = json.loads(self.ws.recv(timeout=30))
            if msg.get("id") == self.n:
                if "error" in msg:
                    raise AssertionError(msg["error"])
                return msg["result"]

    def call(self, name, *args):
        expr = f"({_function_source(name)})(...{json.dumps(list(args))})"
        r = self.send("Runtime.evaluate", {"expression": expr, "awaitPromise": True, "returnByValue": True})
        if r.get("exceptionDetails"):
            raise AssertionError(r["exceptionDetails"])
        return r["result"]["value"]

    def js(self, expr):
        return self.send("Runtime.evaluate", {"expression": expr, "returnByValue": True})["result"].get("value")


@pytest.fixture(scope="module")
def page():
    profile = tempfile.mkdtemp(prefix="nd-chrome-")
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    proc = subprocess.Popen([CHROME, "--headless=new", f"--remote-debugging-port={port}", f"--user-data-dir={profile}",
                             "--autoplay-policy=no-user-gesture-required", "--no-first-run", "--disable-gpu", TEST_PAGE],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        target = None
        for _ in range(60):
            try:
                targets = json.loads(urllib.request.urlopen(f"http://127.0.0.1:{port}/json", timeout=2).read())
                target = next((t for t in targets if t.get("type") == "page" and t.get("url", "").startswith("file:")), None)
                if target:
                    break
            except OSError:
                pass
            time.sleep(0.5)
        assert target, "headless Chrome did not start"
        with connect(target["webSocketDebuggerUrl"], max_size=50_000_000) as ws:
            p = Page(ws)
            for _ in range(40):
                if p.js("document.readyState") == "complete":
                    break
                time.sleep(0.25)
            yield p
    finally:
        proc.terminate()
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()
        shutil.rmtree(profile, ignore_errors=True)


def _ref(snap, name):
    return next(e["ref"] for e in snap["elements"] if e["name"] == name)


def test_snapshot_lists_controls_by_role_and_label(page):
    snap = page.call("snapshot", 100)
    names = {e["name"]: e for e in snap["elements"]}
    assert snap["title"] == "NeuroDesk test shop"
    assert names["Search products"]["role"] == "textbox"
    assert names["Size"]["role"] == "combobox"
    assert names["Buy now"]["role"] == "button" and names["Sold out"]["disabled"]
    assert names["Password"]["sensitive"] and names["Card"]["sensitive"] and "value" not in {k for k, v in names["Password"].items() if v is not None}


def test_type_and_submit_a_form(page):
    snap = page.call("snapshot", 100)
    r = page.call("typeRef", _ref(snap, "Search products"), "winter coat", True)
    assert r["ok"] and r["value"] == "winter coat"
    assert page.js("document.getElementById('out').textContent") == "searched:winter coat"


def test_never_types_passwords_or_card_numbers(page):
    snap = page.call("snapshot", 100)
    for field in ("Password", "Card"):
        r = page.call("typeRef", _ref(snap, field), "secret", False)
        assert r["ok"] is False and r["code"] == "sensitive_field"
    assert page.js("document.getElementById('pw').value") == ""


def test_select_and_click_and_stale_refs(page):
    snap = page.call("snapshot", 100)
    assert page.call("selectRef", _ref(snap, "Size"), "Large")["selected"] == "Large"
    assert page.js("document.getElementById('size').value") == "l"
    assert page.call("clickRef", _ref(snap, "Buy now"))["ok"]
    assert page.js("document.getElementById('out').textContent") == "bought"
    assert page.call("clickRef", "nd-99999")["code"] == "stale"
    disabled = next(e["ref"] for e in snap["elements"] if e["name"] == "Sold out")
    assert page.call("clickRef", disabled)["code"] == "disabled"


def test_guard_sees_the_login_field(page):
    g = page.call("guard")
    assert g["login"] is True and g["captcha"] is False


def test_extract_text_links_and_search(page):
    t = page.call("extractText", 5000)
    assert "Winter coats" in t["headings"] and "Long text about Flutter" in t["text"]
    links = page.call("extractLinks", 50)["links"]
    assert {"text": "Flutter desktop docs", "url": "https://docs.flutter.dev/desktop"} in links
    s = page.call("searchPage", "flutter")
    assert s["count"] >= 3


def test_products_structured_and_visible_with_price_filter(page):
    r = page.call("products", 20, 5000, None)["results"]
    titles = {p["title"]: p for p in r}
    assert titles["Wool Winter Coat"]["price"] == 4500 and titles["Wool Winter Coat"]["currency"] == "PKR"
    assert titles["Wool Winter Coat"]["availability"] == "InStock" and titles["Wool Winter Coat"]["source"] == "structured"
    assert titles["Long Trench Coat for Men"]["price"] == 3999 and titles["Long Trench Coat for Men"]["source"] == "visible"
    assert "Puffer Jacket Deluxe" not in titles and "Leather Biker Jacket Premium" not in titles  # over PKR 5,000


def test_site_extractors(page):
    g = page.call("googleResults", 5)["results"]
    assert g[0]["title"] == "Flutter desktop docs" and g[0]["domain"] == "docs.flutter.dev" and "official guide" in g[0]["snippet"]
    y = page.call("youtubeResults", 10)["results"]
    assert y[0] == {"title": "Surah Yaseen full recitation", "url": "https://www.youtube.com/watch?v=abc123", "channel": "Quran Channel",
                    "duration": "12:34", "thumbnail": "", "meta": []}
    f = page.call("flights", 5)["results"]
    assert f[0]["price"] == 85000 and f[0]["currency"] == "PKR" and f[0]["stops"] == 0 and f[0]["airline"] == "Emirates" and f[0]["duration"] == "3 hr 20 min"
    u = page.call("upworkJobs", 5)["results"]
    assert u[0]["title"] == "Flutter developer for desktop app" and u[0]["skills"] == ["Flutter", "Dart"] and "$500" in u[0]["budget"]


def test_media_controls_are_verified(page):
    r = page.call("media", "play", None)
    assert r["ok"] and r["verified"] and r["state"]["playing"]
    r = page.call("media", "pause", None)
    assert r["verified"] and not r["state"]["playing"]
    r = page.call("media", "volume", 40)
    assert r["state"]["volume"] == 40 and not r["state"]["muted"]
    r = page.call("media", "volume_up", 10)
    assert r["state"]["volume"] == 50
    r = page.call("media", "mute", None)
    assert r["verified"] and r["state"]["muted"]
    assert page.call("media", "dance", None)["code"] == "bad_args"


def test_scroll_and_keys(page):
    assert page.call("scrollPage", "down", 500)["y"] > 0
    assert page.call("scrollPage", "top", 0)["y"] == 0
    assert page.call("pressKey", "Escape")["ok"]
    assert page.call("pressKey", "F12")["code"] == "bad_key"
