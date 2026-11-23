"""Field understanding: which saved detail answers which form field, when the labels do not match word for word
("Mobile No. *" ← "Phone", "Name of institution" ← "University").

The model only CHOOSES a saved detail for a field and says how sure it is. It never writes a value: the value is the one
the user saved, so nothing is invented, and sensitive or not-allowed details are never offered to it. Fields it is not
sure about (below form_values.LOW_CONFIDENCE) are filled but shown in yellow in the review."""

import json
import logging
from typing import Optional

from app.services import form_values

log = logging.getLogger("neurodesk.forms")
MIN_CONFIDENCE = 0.5  # below this the field stays empty and is asked for
MAX_FIELDS = 40


def _field_card(f, meta: dict) -> dict:
    return {
        "id": f.stable_key,
        "label": f.label.rstrip(" *"),
        "type": f.field_type,
        **{k: meta[k] for k in ("placeholder", "description", "section", "options") if meta.get(k)},
    }


def build_messages(cards: list, saved_labels: list) -> list:
    system = (
        "You match web-form fields to the user's saved personal details. Reply with JSON only: "
        '{"matches":[{"field_id":"...","detail":"<one of the saved detail labels, exactly>","confidence":0.0-1.0}]}. '
        "Only match when the detail really is the answer to the field. Leave a field out when no saved detail fits. "
        "Never invent a detail. Confidence 0.9+ means the same meaning; 0.5-0.8 means a likely but uncertain match."
    )
    user = json.dumps({"fields": cards, "saved_details": saved_labels}, ensure_ascii=False)
    return [{"role": "system", "content": system}, {"role": "user", "content": user}]


def parse_reply(text: Optional[str], valid_fields: set, valid_details: set) -> list:
    """[(field_id, detail label, confidence)] with only known ids/labels and sane confidences."""
    try:
        data = json.loads(text or "")
    except (TypeError, ValueError):
        return []
    out, seen = [], set()
    for m in (data.get("matches") if isinstance(data, dict) else None) or []:
        if not isinstance(m, dict):
            continue
        fid, det = m.get("field_id"), m.get("detail")
        try:
            conf = round(float(m.get("confidence")), 2)
        except (TypeError, ValueError):
            continue
        if fid in valid_fields and det in valid_details and fid not in seen and conf >= MIN_CONFIDENCE:
            seen.add(fid)
            out.append((fid, det, min(conf, 1.0)))
    return out


def suggest(fields: list, metas: dict, saved: list, ask=None) -> list:
    """[(field, saved item, confidence)] for the fields no word-for-word match covered. `saved` holds only the items the
    user allowed to be used automatically. `ask` is the model call (default: ai_service.llm_json); it can return None."""
    if not fields or not saved:
        return []
    if ask is None:
        from app.services.ai_service import llm_json as ask
    fields = fields[:MAX_FIELDS]
    by_label = {i.label: i for i in saved}
    try:
        reply = ask(
            build_messages([_field_card(f, metas.get(f.stable_key, {})) for f in fields], list(by_label)),
            max_tokens=1200,
        )
    except Exception as exc:  # the model being down must never stop a form
        log.warning("Field mapping model failed: %s", str(exc)[:160])
        return []
    byid = {f.stable_key: f for f in fields}
    return [(byid[fid], by_label[det], conf) for fid, det, conf in parse_reply(reply, set(byid), set(by_label))]


def confidence_text(conf: float) -> str:
    return f"{form_values.score(conf):.2f}"
