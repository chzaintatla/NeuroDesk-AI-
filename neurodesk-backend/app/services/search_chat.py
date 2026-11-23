"""Web search from the chat: "search lahore weather", "show me office chairs", "best chairs to buy".

The results come from a search API (app/services/search_service.py), not from a scraped results page, so no PC or browser is
needed and the answer arrives in a couple of seconds as tappable cards: Open on PC, Open here. Shopping questions are ranked
toward stores and marketplaces. Without a search API key this does nothing and the request goes on to the rest of NeuroDesk."""

import asyncio
import json
import re
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Conversation, User
from app.services import search_service
from app.services.email_chat import _finish, _start

# things that are about this PC, not the web
_LOCAL = re.compile(
    r"\b(?:file|files|folder|folders|document|documents|pdf|docx?|xlsx?|downloads?|desktop|drive|usb|on\s+(?:my|this)\s+(?:pc|computer|laptop|phone)|"
    r"installed|app|apps|application|extension|email|emails|inbox|gmail|tab|tabs|window|windows|process|service|log|logs)\b|[A-Za-z]:\\",
    re.I,
)
_VERB = re.compile(
    r"^\s*(?:please\s+)?(?:search|google|look\s*up)\s+(?:the\s+(?:web|internet)\s+for\s+|online\s+for\s+|for\s+|me\s+)?(?P<q>.+?)\s*[.!?]*\s*$",
    re.I,
)
_SHOW_SITES = re.compile(
    r"^\s*(?:please\s+)?(?:show|get|give)\s+me\s+(?:the\s+)?(?:top\s+\d+\s+|best\s+)?(?P<q>.+?\s+(?:websites?|sites?|shops?|stores?|links?|options|places\s+to\s+buy|marketplaces?))\s*[.!?]*\s*$",
    re.I,
)
_SHOW = re.compile(
    r"^\s*(?:please\s+)?(?:show|find|get)\s+(?:me\s+)?(?:some\s+|the\s+|best\s+)?(?P<q>.+?)\s*[.!?]*\s*$", re.I
)
_DIKHAO = re.compile(r"^\s*(?P<q>.+?)\s+(?:dikhao|dikha\s*do|dikhaiye|dikhaye|batao|bata\s*do)\s*[.!?]*\s*$", re.I)
_COUNT = re.compile(r"\b(?:top|first)\s+(\d{1,2})\b", re.I)


def extract_query(text: str) -> Optional[tuple]:
    """(query, count) when the message is a request to search the web, else None."""
    t = (text or "").strip()
    if not t or len(t) > 300 or _LOCAL.search(t) or re.search(r"https?://", t):
        return None
    m = _SHOW_SITES.match(t) or _VERB.match(t)
    q = m.group("q") if m else None
    if q is None:
        m = _DIKHAO.match(t) or _SHOW.match(t)
        cand = m.group("q") if m else None
        if cand and search_service.is_shopping_intent(
            cand
        ):  # "show me office chairs": only product-like asks, so "show me the logs" is not a search
            q = cand
    if not q:
        return None
    count = 10
    c = _COUNT.search(t)
    if c:
        count = max(1, min(int(c.group(1)), 20))
        q = _COUNT.sub("", q).strip()
    q = re.sub(r"^(?:a|an|some|the)\s+", "", q.strip(), flags=re.I)
    if (
        re.match(r"(?:my|our)\b", q, re.I)
        or re.search(r"\b(?:cv|resume|invoice|receipt|report|notes?|photos?|screenshots?)\b", q, re.I)
        and not search_service.is_shopping_intent(q)
    ):
        return None  # something of the user's own
    q = re.sub(
        r"^\s*(?:the\s+)?(?:top|best)\s+(?=\w)",
        lambda m_: m_.group(0) if search_service.is_shopping_intent(q) else "",
        q,
    ).strip(" .?")
    return (q, count) if len(q) >= 2 else None


async def handle(
    db: Session, user: User, device_id: Optional[int], text: str, conv: Optional[Conversation], source: str
):
    if conv is None or search_service.provider() is None:
        return None
    found = extract_query(text)
    if found is None:
        return None
    query, count = found
    command, card = await _start(
        db,
        user,
        device_id,
        conv,
        f'Search the web for "{query}"',
        {"tool": "web", "action": "search_results", "agent_type": "server", "query": query},
        source,
    )
    try:
        links = await asyncio.to_thread(search_service.web_search, query, count)
    except search_service.SearchUnavailable as exc:
        return await _finish(db, user, command, card, "failed", str(exc))
    except Exception:
        return await _finish(db, user, command, card, "failed", "The search did not work. Try again in a moment.")
    meta = search_service.format_link_results_meta(query, links)
    shop = search_service.is_shopping_intent(query)
    lines = [f'**{len(links)} result(s) for "{query}"**' + (" — stores and marketplaces first" if shop else "")]
    lines += [
        f"{i + 1}. [{l['title']}]({l['url']}) — {l['domain']}"
        + (f" — {l['currency'] + ' ' if l.get('currency') else ''}{l['price']}" if l.get("price") is not None else "")
        for i, l in enumerate(links)
    ]
    if shop:
        lines.append("\nPrices are as the search result showed them; they can change on the site.")
    return await _finish(
        db,
        user,
        command,
        card,
        "completed",
        f"__link_results:{json.dumps(meta, ensure_ascii=False)}\n" + "\n".join(lines),
        {"kind": "link_results", "query": query, "count": len(links)},
    )
