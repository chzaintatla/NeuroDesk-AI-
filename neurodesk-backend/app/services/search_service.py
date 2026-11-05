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
    "daraz.pk", "amazon.com", "amazon.co.uk", "amazon.in", "ikea.com", "ikea.com.pk",
    "aliexpress.com", "olx.com.pk", "telemart.pk", "ishopping.pk", "walmart.com",
    "ebay.com", "shophive.com", "priceoye.pk", "czone.com.pk", "paklap.pk",
    "target.com", "bestbuy.com", "etsy.com", "jumia.com"
}

# Domains typically non-commercial/informational
BLOG_FORUM_DOMAINS = {
    "wikipedia.org", "medium.com", "quora.com", "reddit.com", "pinterest.com",
    "blogger.com", "wordpress.com", "tumblr.com"
}

# Patterns indicating shopping intent
SHOPPING_INTENT_PATTERN = re.compile(
    r"\b(buy|purchase|price|cost|shop|shopping|order|deal|deals|discount|sale|store|"
    r"chair|chairs|table|laptop|phone|mobile|shoes|clothes|shoes|headphones|monitor|"
    r"daraz|amazon|ikea|aliexpress|olx|kharid|khareed|qeemat|sasta|mehenga)\b",
    re.IGNORECASE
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
    query: str,
    results: List[Dict[str, Any]],
    count: int = 10,
    max_per_domain: int = 2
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
    return {
        "kind": "link_results",
        "query": query,
        "count": len(links),
        "links": links
    }
