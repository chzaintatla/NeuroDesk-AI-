"""Phase 12 Part A: web search from the chat as cards, from a search API (no scraping), ranked toward stores for shopping."""

import json

import pytest

from app.services import search_chat, search_service as ss
from test_browser_chat import chat  # noqa: F401  (the simulated chat fixture)


# ---------------------------------------------------------------- what is a web search


@pytest.mark.parametrize(
    "text,expected",
    [
        ("search lahore weather", ("lahore weather", 10)),
        ("google pakistan visa fees", ("pakistan visa fees", 10)),
        ("look up python tutorials", ("python tutorials", 10)),
        ("show me office chairs", ("office chairs", 10)),
        ("chairs dikhao", ("chairs", 10)),
        ("show me the top 5 chair websites", ("chair websites", 5)),
        ("find me a cheap laptop under 50000", ("cheap laptop under 50000", 10)),
        ("search for the best headphones", ("best headphones", 10)),
    ],
)
def test_what_counts_as_a_web_search(text, expected):
    assert search_chat.extract_query(text) == expected


@pytest.mark.parametrize(
    "text",
    [
        "find my cv",
        "search invoice",
        "search my downloads for invoice",
        "show me the logs",
        "open youtube",
        "find report.pdf",
        "search for files in documents",
        "show me my emails",
        "search C:\\Users for notes",
        "search https://example.com",
        "show me running apps",
        "",
    ],
)
def test_things_about_this_pc_are_not_web_searches(text):
    assert search_chat.extract_query(text) is None


# ---------------------------------------------------------------- the search APIs


def test_api_replies_are_read():
    brave = {
        "web": {
            "results": [
                {
                    "title": "T",
                    "url": "https://a.com/x",
                    "description": "a <strong>b</strong>",
                    "profile": {"img": "https://a.com/i.png"},
                }
            ]
        }
    }
    assert ss.parse_brave(brave) == [
        {"title": "T", "url": "https://a.com/x", "snippet": "a b", "favicon": "https://a.com/i.png"}
    ]
    assert ss.parse_google_cse({"items": [{"title": "G", "link": "https://g.com", "snippet": "s"}]}) == [
        {"title": "G", "url": "https://g.com", "snippet": "s"}
    ]
    serp = {
        "organic_results": [{"title": "O", "link": "https://o.com", "snippet": "s"}],
        "shopping_results": [{"title": "S", "link": "https://shop.com/p", "source": "Shop", "extracted_price": 99}],
    }
    out = ss.parse_serpapi(serp)
    assert [r["url"] for r in out] == ["https://o.com", "https://shop.com/p"] and out[1]["price"] == 99
    assert ss.parse_brave({}) == [] and ss.parse_google_cse(None) == [] and ss.parse_serpapi({"x": 1}) == []


def test_prices_in_snippets():
    assert ss.price_in("Office chair Rs. 12,500 only") == (12500, "PKR")
    assert ss.price_in("Chair for $49.99") == (49.99, "USD")
    assert ss.price_in("PKR 8,000") == (8000, "PKR") and ss.price_in("no price here") == (None, None)


def test_shopping_results_put_stores_before_blogs_and_one_site_cannot_crowd():
    raw = [{"title": f"blog {i}", "url": f"https://medium.com/p{i}"} for i in range(3)] + [
        {"title": "Chair at Daraz", "url": "https://www.daraz.pk/chair"},
        {"title": "Chair 2 at Daraz", "url": "https://www.daraz.pk/chair2"},
        {"title": "Chair 3 at Daraz", "url": "https://www.daraz.pk/chair3"},
        {"title": "IKEA", "url": "https://www.ikea.com/chair"},
        {"title": "Wikipedia", "url": "https://en.wikipedia.org/wiki/Chair"},
    ]
    out = ss.rank_and_dedupe_search_results("buy office chair", raw, count=10)
    domains = [r["domain"] for r in out]
    assert (
        domains[0] in ("daraz.pk", "ikea.com") and domains.count("daraz.pk") == 2 and domains.count("medium.com") == 2
    )
    assert domains.index("daraz.pk") < domains.index("medium.com")
    plain = ss.rank_and_dedupe_search_results("history of art", raw, count=3)
    assert plain[0]["domain"] == "medium.com"  # no shopping intent: the engine's order stands


def test_no_key_means_no_search(monkeypatch):
    for k in ("BRAVE_SEARCH_API_KEY", "GOOGLE_CSE_KEY", "GOOGLE_CSE_ID", "SERPAPI_KEY"):
        monkeypatch.setattr(ss.settings, k, None)
    assert ss.provider() is None
    with pytest.raises(ss.SearchUnavailable):
        ss.web_search("x")
    monkeypatch.setattr(ss.settings, "SERPAPI_KEY", "k")
    assert ss.provider() == "serpapi"
    monkeypatch.setattr(ss.settings, "GOOGLE_CSE_KEY", "a"), monkeypatch.setattr(ss.settings, "GOOGLE_CSE_ID", "b")
    assert ss.provider() == "google_cse"
    monkeypatch.setattr(ss.settings, "BRAVE_SEARCH_API_KEY", "z")
    assert ss.provider() == "brave"


def test_web_search_calls_the_api_ranks_and_limits(monkeypatch):
    monkeypatch.setattr(ss.settings, "BRAVE_SEARCH_API_KEY", "k")
    seen = {}

    def fake_get(url, params, headers=None):
        seen.update(url=url, params=params, headers=headers)
        return {
            "web": {
                "results": [
                    {"title": f"r{i}", "url": f"https://site{i}.com/p", "description": "Rs. 5,000" if i == 0 else ""}
                    for i in range(20)
                ]
                + [{"title": "dup", "url": "https://site0.com/p"}, {"title": "bad", "url": "javascript:alert(1)"}]
            }
        }

    monkeypatch.setattr(ss, "_get", fake_get)
    out = ss.web_search("chairs", 5)
    assert len(out) == 5 and seen["headers"]["X-Subscription-Token"] == "k" and seen["params"]["count"] == 10
    assert out[0]["price"] == 5000 and out[0]["currency"] == "PKR"
    assert all(r["url"].startswith("https://") for r in out) and len({r["url"] for r in out}) == 5


@pytest.mark.parametrize("status,needle", [(401, "refused the key"), (429, "limit"), (500, r"error \(500\)")])
def test_api_failures_are_told_plainly(monkeypatch, status, needle):
    class R:
        status_code = status

        def json(self):
            return {}

    monkeypatch.setattr(ss.requests, "get", lambda *a, **k: R())
    with pytest.raises(ss.SearchUnavailable, match=needle):
        ss._get("https://x", {})


# ---------------------------------------------------------------- in the chat


def _links(n=3):
    return [
        {
            "title": f"Chair {i}",
            "url": f"https://shop{i}.com/c",
            "domain": f"shop{i}.com",
            "favicon": "f",
            "snippet": "s",
            "price": 100 * i or None,
        }
        for i in range(n)
    ]


def test_chat_answers_with_cards(chat, monkeypatch):
    monkeypatch.setattr(ss, "provider", lambda: "brave")
    monkeypatch.setattr(ss, "web_search", lambda q, c=10: _links(3))
    chat.say("show me office chairs")
    msg = chat.last()
    assert msg["content"].startswith("__link_results:")
    payload = json.loads(msg["content"].split("\n")[0][len("__link_results:") :])
    assert payload["kind"] == "link_results" and payload["query"] == "office chairs" and len(payload["links"]) == 3
    assert "stores and marketplaces first" in msg["content"] and "Chair 1" in msg["content"]
    assert chat.meta(msg)["kind"] == "link_results"


def test_chat_says_why_when_the_search_fails(chat, monkeypatch):
    monkeypatch.setattr(ss, "provider", lambda: "brave")

    def boom(q, c=10):
        raise ss.SearchUnavailable("The search service's limit is used up for now. Try again later.")

    monkeypatch.setattr(ss, "web_search", boom)
    chat.say("search python tutorials")
    assert "limit is used up" in chat.last()["content"]


def test_without_a_key_the_request_goes_on(chat, monkeypatch):
    monkeypatch.setattr(ss, "provider", lambda: None)
    called = []
    monkeypatch.setattr(ss, "web_search", lambda *a, **k: called.append(1))
    chat.say("search python tutorials")
    assert not called  # the rest of NeuroDesk handled (or ignored) it as before


def test_open_on_pc_button_sends_a_command_that_opens_the_page(chat):
    """The card's "Open on PC" button sends this chat text; it must become an open-site step for the PC."""
    chat.say('Open "https://www.daraz.pk/office-chairs" in browser')
    from app.database.models import Command

    chat.db.expire_all()
    cmd = chat.db.query(Command).filter(Command.conversation_id == chat.conv).order_by(Command.id.desc()).first()
    plan = json.loads(cmd.execution_plan or "{}")
    assert "daraz.pk/office-chairs" in json.dumps(plan), plan
