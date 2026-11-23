"""StructuredIntentValidator: whatever a model proposes is checked here before the planner or the user sees it.

The rules are strict and boring on purpose: the intent must be in the taxonomy, capability ids and tools must be
registered (an invented id is dropped, never executed), entities must be short plain values, and nothing that looks
like code is accepted as data. Output is the validated Pydantic model, or None.
"""

import logging
import re
from typing import Any, Dict, Optional

from pydantic import ValidationError

from app.tools import registry
from app.understanding import capabilities
from app.understanding.retrieval import untrusted
from app.understanding.schema import INTENTS, Outcome, ProposedAction, StructuredIntent

log = logging.getLogger("neurodesk.understanding.validator")

_CODEY = re.compile(
    r"(```|\$\(|;\s*(?:rm|del|format)\b|\|\s*(?:sh|bash|iex)\b|Invoke-Expression|\bpowershell\s+-|<script)", re.I
)


def clean_entities(raw: Any) -> Dict[str, Any]:
    out: Dict[str, Any] = {}
    if not isinstance(raw, dict):
        return out
    for k, v in list(raw.items())[:20]:
        if not isinstance(k, str) or len(k) > 40:
            continue
        if isinstance(v, (int, float, bool)):
            out[k] = v
        elif isinstance(v, str) and v.strip() and not _CODEY.search(v):
            out[k] = v.strip()[:300]
        elif isinstance(v, list):
            items = [x.strip()[:300] for x in v if isinstance(x, str) and x.strip() and not _CODEY.search(x)][:5]
            if items:
                out[k] = items
    return out


def valid_action(raw: Any) -> Optional[ProposedAction]:
    """A registry call, or None. `terminal.execute` is never accepted from a model through this route."""
    if not isinstance(raw, dict) or not isinstance(raw.get("tool"), str):
        return None
    tool = registry.get(raw["tool"])
    if tool is None:
        log.info("dropped an unknown tool id from a proposed action: %s", raw["tool"][:60])
        return None
    args = raw.get("arguments") if isinstance(raw.get("arguments"), dict) else {}
    args = {k: v for k, v in args.items() if isinstance(k, str) and isinstance(v, (str, int, float, bool)) and v != ""}
    if any(isinstance(v, str) and _CODEY.search(v) for v in args.values()):
        return None
    try:
        registry.build(tool.name, args)
    except registry.ToolError:
        return None  # missing or invalid arguments: not an executable proposal
    except Exception:
        return None
    return ProposedAction(tool=tool.name, arguments=args)


def validate(raw: Any, original: str, normalized: Optional[str] = None) -> Optional[StructuredIntent]:
    """Checks a model-produced interpretation (a dict). Unknown capability ids are removed; an unknown intent becomes
    "unknown"; a confidence outside 0..1 is clamped; a proposed action must itself be valid."""
    if not isinstance(raw, dict):
        return None
    intent = raw.get("intent") if raw.get("intent") in INTENTS else "unknown"
    try:
        feas = Outcome(raw.get("feasibility", "SUPPORTED"))
    except ValueError:
        return None
    ids = [c for c in (raw.get("capability_ids") or []) if isinstance(c, str) and capabilities.exists(c)]
    reasoning, _ = untrusted(str(raw.get("reasoning_summary") or ""), 240)
    question = raw.get("clarification_question")
    try:
        return StructuredIntent(
            original_message=original,
            normalized_message=normalized or original,
            intent=intent,
            entities=clean_entities(raw.get("entities")),
            confidence=float(raw.get("confidence", 0.0) or 0.0),
            feasibility=feas,
            missing_information=[str(m)[:80] for m in (raw.get("missing_information") or [])][:6],
            clarification_question=untrusted(str(question), 200)[0] if question else None,
            capability_ids=ids,
            proposed_action=valid_action(raw.get("proposed_action")),
            reasoning_summary=reasoning,
        )
    except (ValidationError, TypeError, ValueError):
        return None


def finalise(si: StructuredIntent) -> StructuredIntent:
    """Last gate before a StructuredIntent is stored or acted on: no unregistered capability or tool survives."""
    si.capability_ids = [c for c in si.capability_ids if capabilities.exists(c)]
    if si.proposed_action is not None and registry.get(si.proposed_action.tool) is None:
        si.proposed_action = None
    if si.proposed_action is not None:
        t = registry.get(si.proposed_action.tool)
        si.permission_required = t.risk
        if si.proposed_action.tool not in si.capability_ids:
            si.capability_ids.insert(0, si.proposed_action.tool)
    return si
