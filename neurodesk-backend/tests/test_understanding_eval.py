"""Repeatable evaluation of the understanding layer on tests/eval/commands.json, against the pre-existing keyword baseline.

Every case runs through the real pipeline (HTTP -> plan_and_dispatch) with the PC's state seeded from the case, and the
reading is taken from the stored interpretation. The report is written to docs/understanding_eval_report.json. The model
is not used (no API key in tests), so these numbers describe the rules + retrieval layer, not the LLM planner.
"""

import json
import time
import uuid
from pathlib import Path

import pytest

from app.database.models import Command, CommandInterpretation, InstalledApplication
from app.services import device_state_service
from app.understanding import evaluation
from app.websocket.manager import manager

REPORT = Path(__file__).resolve().parents[2] / "docs" / "understanding_eval_report.json"
DEFAULT_INSTALLED = ["Google Chrome", "Microsoft Edge", "Visual Studio Code", "Spotify", "Notepad"]


def _seed(db, device, ctx):
    db.query(InstalledApplication).filter(InstalledApplication.device_id == device.id).delete()
    for n in ctx.get("installed", DEFAULT_INSTALLED):
        db.add(InstalledApplication(device_id=device.id, name=n, app_id=uuid.uuid4().hex[:32], launchable=True))
    db.commit()
    device_state_service.forget(device.id)
    state = {
        k: v
        for k, v in {
            "active_application": ctx.get("active_app"),
            "open_applications": ctx.get("open_apps"),
            "last_folder": ctx.get("last_folder"),
            "workspace": ctx.get("workspace"),
            "last_file": ctx.get("last_file"),
        }.items()
        if v
    }
    device_state_service.merge_state(
        db,
        device.id,
        {k: None for k in ("active_application", "open_applications", "last_folder", "workspace", "last_file")},
    )
    if state:
        device_state_service.merge_state(db, device.id, state)


def _seed_history(db, user, device, conv, paths):
    """Earlier tasks of this chat (already finished), so "it" has something to point at. Returns their ids."""
    rows = []
    for p in reversed(paths):  # the list is newest first
        rows.append(
            Command(
                user_id=user.id,
                device_id=device.id,
                command="earlier",
                status="completed",
                conversation_id=conv,
                execution_plan=json.dumps({"registry_tool": "file.copy", "arguments": {"path": p}}),
            )
        )
    db.add_all(rows)
    db.commit()
    return [r.id for r in rows]


def run_case(client, auth, db, user, device, case, monkeypatch):
    ctx = case.get("context", {})
    monkeypatch.setattr(manager, "has_desktop", lambda did, on=ctx.get("online", True): on)
    _seed(db, device, ctx)
    conv = client.post("/conversations", json={}, headers=auth).json()["id"]
    seeded = _seed_history(db, user, device, conv, ctx["recent_paths"]) if ctx.get("recent_paths") else []
    t0 = time.perf_counter()
    r = client.post(
        f"/conversations/{conv}/messages", json={"content": case["message"], "device_id": device.id}, headers=auth
    )
    ms = (time.perf_counter() - t0) * 1000
    assert r.status_code == 200, (case["id"], r.text)
    db.expire_all()
    row = (
        db.query(CommandInterpretation)
        .filter(CommandInterpretation.conversation_id == conv)
        .order_by(CommandInterpretation.id)
        .first()
    )
    assert row is not None, f"no interpretation stored for {case['id']}: {case['message']}"
    si = json.loads(row.structured_result)
    pa = si.get("proposed_action")
    # nothing ever reports back from a PC here, so a task that is "completed" must be an in-chat answer; anything else is a false success
    false_success = False
    for c in (
        db.query(Command)
        .filter(Command.conversation_id == conv, Command.status == "completed", ~Command.id.in_(seeded or [0]))
        .all()
    ):
        plan = json.loads(c.execution_plan or "{}")
        if plan.get("action") not in ("answer", "stop") and plan.get("type") not in (
            "understanding_clarification",
            "clarification",
            "selection",
        ):
            false_success = True
    return evaluation.Observed(
        intent=row.intent,
        outcome=row.feasibility,
        tool=pa["tool"] if pa else None,
        entities=si.get("entities") or {},
        latency_ms=ms,
        proposed_action=bool(pa),
        false_success=false_success,
    ), si


@pytest.fixture(scope="module")
def cases():
    return evaluation.load()


def test_dataset_is_well_formed(cases):
    assert len(cases) >= 70
    cats = {c["category"] for c in cases}
    assert {
        "misspelled",
        "ambiguous",
        "multistep",
        "unsupported",
        "adversarial",
        "reference",
        "voice",
        "question",
    } <= cats
    ids = [c["id"] for c in cases]
    assert len(ids) == len(set(ids))
    from app.understanding import capabilities

    for c in cases:
        cap = c["expect"].get("capability")
        assert cap is None or capabilities.exists(cap), c
        tool = c["expect"].get("tool")
        assert tool is None or capabilities.exists(tool), c


def test_evaluation_against_baseline(client, auth, db, user, device, cases, monkeypatch):
    observed, failures = [], []
    for case in cases:
        o, si = run_case(client, auth, db, user, device, case, monkeypatch)
        observed.append(o)
        exp = case["expect"]
        if o.outcome != exp["outcome"] or (exp.get("intent") and o.intent != exp["intent"]):
            failures.append(
                {
                    "id": case["id"],
                    "message": case["message"],
                    "expected": exp,
                    "got": {"intent": o.intent, "outcome": o.outcome, "tool": o.tool},
                }
            )
    new = evaluation.metrics(cases, observed)
    base_obs = [evaluation.baseline(c["message"]) for c in cases]
    base = evaluation.metrics(cases, base_obs)
    base["note"] = (
        "keyword fallback planner, as before the understanding layer (never refuses or asks; intent is not produced)"
    )
    ret = evaluation.retrieval_metrics(cases, k=3)
    langs = evaluation.by_language(cases, observed)
    report = {
        "dataset": "tests/eval/commands.json",
        "cases": len(cases),
        "understanding": new,
        "by_language": langs,
        "baseline": base,
        "retrieval": ret,
        "misses": failures,
    }
    REPORT.parent.mkdir(exist_ok=True)
    REPORT.write_text(json.dumps(report, indent=1), encoding="utf-8")
    print("\n" + json.dumps({k: report[k] for k in ("understanding", "baseline", "retrieval")}, indent=1))
    for f in failures:
        print(
            "MISS",
            f["id"],
            repr(f["message"]),
            "expected",
            f["expected"]["outcome"],
            f["expected"].get("intent"),
            "got",
            f["got"],
        )

    # Acceptance thresholds. The first run (before the normaliser / resolver / safety-pattern fixes it exposed) scored 0.96 outcome accuracy
    # on 78 cases; these sit a little under the measured values so a regression fails but noise does not. Baseline: outcome 0.24.
    assert new["outcome_accuracy"] >= 0.93 and new["outcome_accuracy"] >= base["outcome_accuracy"] + 0.5
    assert new["intent_accuracy"] >= 0.9
    assert new["entity_accuracy"] >= 0.9
    assert new["tool_selection_accuracy"] >= 0.95
    assert new["unsupported_unsafe_precision"] >= 0.95 and new["unsupported_unsafe_recall"] >= 0.95
    assert new["incorrect_action_proposal_rate"] <= 0.02
    assert new["false_success_reporting_rate"] == 0.0
    # Phase 14: the same commands in Urdu, Roman Urdu and mixed: within 5 points of English, and no more wrong actions
    en, other = langs["english"], langs["non_english"]
    assert other["cases"] >= 100, other
    assert other["outcome_accuracy"] >= en["outcome_accuracy"] - 0.05, (en, other)
    assert other["incorrect_action_proposal_rate"] <= en["incorrect_action_proposal_rate"] + 0.005, (en, other)
    assert ret["top_3_relevance"] >= 0.8
    assert ret["retrieval_latency_ms_p95"] < 100
    assert new["latency_ms_p95"] < 2000
