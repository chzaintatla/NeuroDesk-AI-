import pytest
from app.services.search_service import (
    extract_domain,
    is_shopping_intent,
    rank_and_dedupe_search_results,
    format_link_results_meta,
    favicon_for_domain,
)


def test_extract_domain():
    assert extract_domain("https://www.daraz.pk/products/office-chair-i123.html") == "daraz.pk"
    assert extract_domain("http://amazon.com/dp/B08XYZ") == "amazon.com"
    assert extract_domain("invalid-url") == "web"


def test_shopping_intent():
    assert is_shopping_intent("buy ergonomic office chair") is True
    assert is_shopping_intent("chairs dikhao") is True
    assert is_shopping_intent("daraz se headphones price batao") is True
    assert is_shopping_intent("what is the weather today") is False
    assert is_shopping_intent("open visual studio code") is False


def test_rank_and_dedupe_shopping_boost():
    raw = [
        {"title": "10 best chairs to buy (blog)", "url": "https://medium.com/best-chairs", "snippet": "A blog post"},
        {
            "title": "Ergonomic Office Chair",
            "url": "https://www.daraz.pk/products/chair-1",
            "snippet": "Best office chair",
            "price": "14,500 PKR",
        },
        {
            "title": "Another Daraz Chair",
            "url": "https://www.daraz.pk/products/chair-2",
            "snippet": "Mesh chair",
            "price": "18,000 PKR",
        },
        {
            "title": "Third Daraz Chair",
            "url": "https://www.daraz.pk/products/chair-3",
            "snippet": "Executive chair",
            "price": "25,000 PKR",
        },
        {
            "title": "IKEA MARKUS Chair",
            "url": "https://www.ikea.com/products/markus",
            "snippet": "IKEA office chair",
            "price": "$199",
        },
        {
            "title": "Reddit discussion about chairs",
            "url": "https://www.reddit.com/r/BuyItForLife/chairs",
            "snippet": "Reddit opinions",
        },
    ]

    # Query with shopping intent
    results = rank_and_dedupe_search_results("office chairs dikhao", raw, count=5, max_per_domain=2)

    # Daraz and IKEA should rank above medium/reddit blog posts
    assert len(results) <= 5
    top_domains = [r["domain"] for r in results[:2]]
    assert "daraz.pk" in top_domains or "ikea.com" in top_domains

    # Max per domain should be respected (daraz.pk has 3 in raw, but only 2 should remain)
    daraz_count = sum(1 for r in results if r["domain"] == "daraz.pk")
    assert daraz_count == 2

    # Check link payload fields
    first = results[0]
    assert "title" in first
    assert "url" in first
    assert "domain" in first
    assert "favicon" in first
    assert "snippet" in first


def test_format_link_results_meta():
    links = [
        {
            "title": "Daraz Chair",
            "url": "https://daraz.pk/c1",
            "domain": "daraz.pk",
            "favicon": "https://google.com/fav",
            "snippet": "Nice chair",
            "price": "5000",
        }
    ]
    meta = format_link_results_meta("chairs", links)
    assert meta["kind"] == "link_results"
    assert meta["query"] == "chairs"
    assert meta["count"] == 1
    assert meta["links"] == links
