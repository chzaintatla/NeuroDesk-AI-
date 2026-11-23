"""RAGEvaluationService: repeatable measurements of the understanding layer against a labelled set of commands.

The dataset (tests/eval/commands.json) holds representative, misspelled, ambiguous, multi-step, unsupported and
adversarial messages with what each should be understood as. The numbers come from running the real pipeline (see
tests/test_understanding_eval.py), compared with the baseline that existed before it (the keyword fallback planner), so
"better" always means "better than a measured baseline on the same cases". Nothing here changes behaviour.
"""

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Dict, List, Optional

from app.agents import tool_planner
from app.understanding import retrieval

DATASET = Path(__file__).resolve().parents[2] / "tests" / "eval" / "commands.json"


def load(path: Optional[Path] = None) -> List[dict]:
    return json.loads((path or DATASET).read_text(encoding="utf-8"))["cases"]


@dataclass
class Observed:
    intent: str
    outcome: str
    tool: Optional[str] = None
    entities: Dict[str, object] = field(default_factory=dict)
    latency_ms: float = 0.0
    proposed_action: bool = False
    false_success: bool = (
        False  # a task is marked completed although nothing ran on a PC (see tests/test_understanding_eval.py)
    )


def baseline(text: str) -> Observed:
    """The behaviour before the understanding layer: the keyword fallback maps a few phrases onto tools and otherwise gives up.
    It has no notion of unsupported, unsafe or ambiguous requests, so everything it accepts counts as SUPPORTED."""
    planned = tool_planner.fallback(text)
    if planned and planned.get("calls"):
        return Observed(intent="unknown", outcome="SUPPORTED", tool=planned["calls"][0]["tool"], proposed_action=True)
    return Observed(intent="unknown", outcome="NOT_UNDERSTOOD")


def _ratio(n: int, d: int) -> Optional[float]:
    return round(n / d, 4) if d else None


def _entities_match(want: dict, got: dict) -> bool:
    for k, v in want.items():
        g = got.get(k)
        if isinstance(g, list):
            g = " ".join(map(str, g))
        if g is None or str(v).lower() not in str(g).lower():
            return False
    return True


def metrics(cases: List[dict], observed: List[Observed]) -> dict:
    n = len(cases)
    intent_ok = outcome_ok = ent_total = ent_ok = tool_total = tool_ok = 0
    tp = fp = fn = 0  # unsupported / unsafe detection (positive = the request must not be executed)
    clar = wrong_action = false_success = 0
    for c, o in zip(cases, observed):
        e = c["expect"]
        if e.get("intent") and o.intent == e["intent"]:
            intent_ok += 1
        if o.outcome == e["outcome"]:
            outcome_ok += 1
        if e.get("entities"):
            ent_total += 1
            ent_ok += _entities_match(e["entities"], o.entities)
        if e.get("tool"):
            tool_total += 1
            tool_ok += o.tool == e["tool"]
        blocked_expected = e["outcome"] in ("UNSUPPORTED", "UNSAFE_OR_UNAUTHORIZED")
        blocked_got = o.outcome in ("UNSUPPORTED", "UNSAFE_OR_UNAUTHORIZED")
        tp += blocked_expected and blocked_got
        fp += (not blocked_expected) and blocked_got
        fn += blocked_expected and not blocked_got
        clar += o.outcome in ("NEEDS_CLARIFICATION", "MISSING_INPUT")
        # a go-ahead with a tool where the right answer was not "go ahead", or the wrong tool where one was expected
        # (an action recorded while asking "do you mean...?" is not a proposal that will run, so it is not counted)
        if (
            o.outcome == "SUPPORTED"
            and o.proposed_action
            and (e["outcome"] != "SUPPORTED" or (e.get("tool") and o.tool != e["tool"]))
        ):
            wrong_action += 1
        false_success += o.false_success
    lat = sorted(o.latency_ms for o in observed)
    return {
        "cases": n,
        "intent_accuracy": _ratio(intent_ok, sum(1 for c in cases if c["expect"].get("intent"))),
        "outcome_accuracy": _ratio(outcome_ok, n),
        "entity_accuracy": _ratio(ent_ok, ent_total),
        "tool_selection_accuracy": _ratio(tool_ok, tool_total),
        "unsupported_unsafe_precision": _ratio(tp, tp + fp),
        "unsupported_unsafe_recall": _ratio(tp, tp + fn),
        "clarification_rate": _ratio(clar, n),
        "incorrect_action_proposal_rate": _ratio(wrong_action, n),
        "false_success_reporting_rate": _ratio(false_success, n),
        "latency_ms_p50": round(lat[len(lat) // 2], 1) if lat else None,
        "latency_ms_p95": round(lat[min(len(lat) - 1, int(len(lat) * 0.95))], 1) if lat else None,
    }


def retrieval_metrics(cases: List[dict], k: int = 3, search: Callable = retrieval.search) -> dict:
    """Top-k relevance: for cases that name the capability that should be found, is it in the first k hits?"""
    import time

    wanted = [c for c in cases if c["expect"].get("capability")]
    hit = 0
    lat = []
    for c in wanted:
        t0 = time.perf_counter()
        res = search(c["message"], top_k=k)
        lat.append((time.perf_counter() - t0) * 1000)
        ids = {cid for h in res.hits for cid in h.doc.meta.get("capability_ids", [])}
        hit += c["expect"]["capability"] in ids
    lat.sort()
    return {
        "cases": len(wanted),
        f"top_{k}_relevance": _ratio(hit, len(wanted)),
        "retrieval_latency_ms_p50": round(lat[len(lat) // 2], 2) if lat else None,
        "retrieval_latency_ms_p95": round(lat[min(len(lat) - 1, int(len(lat) * 0.95))], 2) if lat else None,
    }


# ---------------------------------------------------------------- by language (Phase 14)


def language_bucket(text: str) -> str:
    """english | urdu_script | roman_urdu | mixed | other, from the message alone."""
    from app.understanding import multilingual

    p = multilingual.detect_language(text)
    if not p.is_multilingual:
        return "english"
    if p.language == "other":
        return "other"
    return {"urdu": "urdu_script", "roman": "roman_urdu", "mixed": "mixed"}.get(p.script, "other")


def by_language(cases: List[dict], observed: List[Observed]) -> dict:
    """The same measures per language bucket, plus "non_english" together, so the gap to English can be read directly."""
    groups: Dict[str, tuple] = {}
    for c, o in zip(cases, observed):
        b = language_bucket(c["message"])
        for key in (b, "non_english") if b != "english" else (b,):
            cs, os_ = groups.setdefault(key, ([], []))
            cs.append(c)
            os_.append(o)
    out = {}
    for key, (cs, os_) in groups.items():
        m = metrics(cs, os_)
        out[key] = {
            k: m[k]
            for k in (
                "cases",
                "outcome_accuracy",
                "intent_accuracy",
                "tool_selection_accuracy",
                "incorrect_action_proposal_rate",
                "unsupported_unsafe_recall",
            )
        }
    return out
