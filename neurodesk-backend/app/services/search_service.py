"""Search service: querying, ranking, deduplicating by domain, and formatting link_results.

Phase 12 Part A:
- web.search_results(query, count=10)
- Domain deduplication: prevent any single domain from crowding the results
- Shopping intent detection: boost e-commerce/store domains (Daraz, Amazon, IKEA, etc.) over blogs
- Structured link_results payload with title, domain, favicon, snippet, price, url
"""

import re
import urllib.parse
from typing import List, Dict, Any, Optional

# Domains preferred when shopping intent is detected
SHOPPING_DOMAINS = {
    "daraz.pk",
    "amazon.com",
    "amazon.co.uk",
    "amazon.in",
    "ikea.com",
    "ikea.com.pk",
    "aliexpress.com",
    "olx.com.pk",
    "telemart.pk",
    "ishopping.pk",
    "walmart.com",
    "ebay.com",
    "shophive.com",
    "priceoye.pk",
    "czone.com.pk",
    "paklap.pk",
    "target.com",
    "bestbuy.com",
    "etsy.com",
    "jumia.com",
}

# Domains typically non-commercial/informational
BLOG_FORUM_DOMAINS = {
    "wikipedia.org",
    "medium.com",
    "quora.com",
    "reddit.com",
    "pinterest.com",
    "blogger.com",
    "wordpress.com",
    "tumblr.com",
}

# Patterns indicating shopping intent
SHOPPING_INTENT_PATTERN = re.compile(
    r"\b(buy|purchase|price|cost|shop|shopping|order|deal|deals|discount|sale|store|"
    r"chair|chairs|table|laptop|phone|mobile|shoes|clothes|shoes|headphones|monitor|"
    r"daraz|amazon|ikea|aliexpress|olx|kharid|khareed|qeemat|sasta|mehenga)\b",
    re.IGNORECASE,
)


def extract_domain(url: str) -> str:
    """Extract clean domain name without leading www."""
    try:
        parsed = urllib.parse.urlparse(url)
        netloc = parsed.netloc.lower()
        if netloc.startswith("www."):
            netloc = netloc[4:]
        return netloc or "web"
    except Exception:
        return "web"


def favicon_for_domain(domain: str) -> str:
    """Returns Google's reliable favicon service URL for a domain."""
    return f"https://www.google.com/s2/favicons?domain={domain}&sz=32"


def is_shopping_intent(query: str) -> bool:
    """Returns True if the search query clearly has commercial or product buying intent."""
    return bool(SHOPPING_INTENT_PATTERN.search(query or ""))


def rank_and_dedupe_search_results(
    query: str, results: List[Dict[str, Any]], count: int = 10, max_per_domain: int = 2
) -> List[Dict[str, Any]]:
    """Ranks and dedupes search results by domain.

    If query has shopping intent, boosts e-commerce marketplaces and stores above blogs.
    Restricts any single domain to at most `max_per_domain` results.
    """
    shopping = is_shopping_intent(query)

    scored: List[tuple] = []
    for idx, r in enumerate(results):
        url = r.get("url") or ""
        domain = r.get("domain") or extract_domain(url)

        # Base score based on original search rank
        score = 100.0 - idx

        # Shopping intent adjustments
        if shopping:
            if any(shop in domain for shop in SHOPPING_DOMAINS):
                score += 50.0
            elif any(blog in domain for blog in BLOG_FORUM_DOMAINS):
                score -= 30.0
            if r.get("price") is not None:
                score += 20.0

        scored.append((score, idx, r, domain))

    # Sort by score descending
    scored.sort(key=lambda x: x[0], reverse=True)

    # Deduplicate by domain
    domain_counts: Dict[str, int] = {}
    final_items: List[Dict[str, Any]] = []

    for _, _, r, domain in scored:
        if domain_counts.get(domain, 0) >= max_per_domain:
            continue
        domain_counts[domain] = domain_counts.get(domain, 0) + 1

        item = {
            "title": (r.get("title") or "Search Result").strip(),
            "url": r.get("url") or "",
            "domain": domain,
            "favicon": r.get("favicon") or favicon_for_domain(domain),
            "snippet": (r.get("snippet") or r.get("description") or "").strip(),
            "price": r.get("price"),
        }
        if r.get("currency"):
            item["currency"] = r["currency"]
        final_items.append(item)

        if len(final_items) >= count:
            break

    return final_items


def format_link_results_meta(query: str, links: List[Dict[str, Any]]) -> Dict[str, Any]:
    """Prepares the structured link_results payload for chat message metadata."""
    return {"kind": "link_results", "query": query, "count": len(links), "links": links}


# ---------------------------------------------------------------- the search APIs (no scraping of results pages)

import logging

import requests

from app.core.config import settings

log = logging.getLogger("neurodesk.search")
_PRICE = re.compile(r"(?:(?:PKR|Rs\.?|₨|USD|\$|£|€)\s?)([\d][\d,]*(?:\.\d{1,2})?)", re.I)
_CURRENCY = {"pkr": "PKR", "rs": "PKR", "₨": "PKR", "$": "USD", "usd": "USD", "£": "GBP", "€": "EUR"}


class SearchUnavailable(Exception):
    """No search API is set up, or it refused. The message says which, for the chat."""


def provider() -> Optional[str]:
    if settings.BRAVE_SEARCH_API_KEY:
        return "brave"
    if settings.GOOGLE_CSE_KEY and settings.GOOGLE_CSE_ID:
        return "google_cse"
    if settings.SERPAPI_KEY:
        return "serpapi"
    return None


def price_in(text: str) -> tuple:
    """(amount, currency) from a snippet such as "Rs. 12,500" or "$49.99", or (None, None)."""
    m = _PRICE.search(text or "")
    if not m:
        return None, None
    amount = float(m.group(1).replace(",", ""))
    sym = re.match(r"[^\d]+", m.group(0)).group(0).strip().rstrip(".").lower()
    return (int(amount) if amount.is_integer() else amount), _CURRENCY.get(sym)


def parse_brave(data: dict) -> List[Dict[str, Any]]:
    out = []
    for r in ((data or {}).get("web") or {}).get("results") or []:
        out.append(
            {
                "title": r.get("title"),
                "url": r.get("url"),
                "snippet": re.sub(r"<[^>]+>", "", r.get("description") or ""),
                "favicon": (r.get("profile") or {}).get("img") or (r.get("meta_url") or {}).get("favicon"),
            }
        )
    return out


def parse_google_cse(data: dict) -> List[Dict[str, Any]]:
    return [
        {"title": r.get("title"), "url": r.get("link"), "snippet": r.get("snippet")}
        for r in (data or {}).get("items") or []
    ]


def parse_serpapi(data: dict) -> List[Dict[str, Any]]:
    out = [
        {"title": r.get("title"), "url": r.get("link"), "snippet": r.get("snippet"), "favicon": r.get("favicon")}
        for r in (data or {}).get("organic_results") or []
    ]
    for r in (data or {}).get("shopping_results") or []:
        if r.get("link"):
            out.append(
                {
                    "title": r.get("title"),
                    "url": r.get("link"),
                    "snippet": r.get("source") or "",
                    "price": r.get("extracted_price"),
                    "currency": None,
                }
            )
    return out


def _get(url: str, params: dict, headers: Optional[dict] = None) -> dict:
    try:
        r = requests.get(url, params=params, headers=headers, timeout=8)
    except requests.RequestException as exc:
        raise SearchUnavailable("The search service could not be reached. Try again in a moment.") from exc
    if r.status_code in (401, 403):
        raise SearchUnavailable(
            "The search service refused the key NeuroDesk has for it. Check the search API key in the server settings."
        )
    if r.status_code == 429:
        raise SearchUnavailable("The search service's limit is used up for now. Try again later.")
    if r.status_code != 200:
        raise SearchUnavailable(f"The search service answered with an error ({r.status_code}).")
    return r.json()


def web_search(query: str, count: int = 10) -> List[Dict[str, Any]]:
    """Ranked, de-duplicated results for a query (up to `count`), from the configured search API."""
    prov = provider()
    if prov is None:
        raise SearchUnavailable("Web search is not set up on the server yet (a search API key is needed).")
    want = max(1, min(int(count), 20))
    fetch = min(20, want * 2)  # ask for more, so that ranking and one-site-per-result limits still leave enough
    q = (query or "").strip()
    if prov == "brave":
        raw = parse_brave(
            _get(
                "https://api.search.brave.com/res/v1/web/search",
                {"q": q, "count": fetch},
                {"X-Subscription-Token": settings.BRAVE_SEARCH_API_KEY, "Accept": "application/json"},
            )
        )
    elif prov == "google_cse":
        raw = []
        for start in range(1, min(fetch, 20) + 1, 10):  # the API returns at most 10 per request
            raw += parse_google_cse(
                _get(
                    "https://www.googleapis.com/customsearch/v1",
                    {
                        "key": settings.GOOGLE_CSE_KEY,
                        "cx": settings.GOOGLE_CSE_ID,
                        "q": q,
                        "num": min(10, fetch - start + 1),
                        "start": start,
                    },
                )
            )
    else:
        raw = parse_serpapi(
            _get(
                "https://serpapi.com/search.json",
                {"engine": "google", "q": q, "num": fetch, "api_key": settings.SERPAPI_KEY},
            )
        )
    seen, items = set(), []
    for r in raw:
        url = (r.get("url") or "").strip()
        if not url.startswith(("http://", "https://")) or url in seen:
            continue
        seen.add(url)
        if r.get("price") is None:
            r["price"], r["currency"] = price_in(f"{r.get('title') or ''} {r.get('snippet') or ''}")
        items.append(r)
    ranked = rank_and_dedupe_search_results(q, items, count=want)
    if not ranked:
        raise SearchUnavailable("The search found no results for that.")
    return ranked
