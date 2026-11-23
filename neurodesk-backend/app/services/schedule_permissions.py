"""What a schedule will need permission for, worked out when it is created, not when it fires.

A schedule runs while nobody is looking at the phone, so a question asked at that moment is never answered and the task just waits.
Instead the task is analysed as it is saved: which permission categories it touches and how risky each action is. The ones that would
ask are shown to the user once ("Allow these so it can run on its own?"), and the categories they approve are stored with the
schedule (params_json["_grants"]). When it fires, those categories pass for that run only (permission_service.SCHEDULED_GRANTS).
Nothing else changes: a category set to "Never allow" still blocks, and the user's global permission settings are not touched."""

import logging
from typing import List, Optional, Tuple

from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.security import permission_service as ps
from app.tools import registry

log = logging.getLogger("neurodesk.schedule_permissions")

GRANTS_KEY = "_grants"
RISK_ORDER = {r: i for i, r in enumerate(ps.RISK_LEVELS)}
CATEGORY_LABEL = {
    "files": "Files and folders",
    "applications": "Apps",
    "browser": "Browser",
    "email": "Email",
    "terminal": "Commands and software",
    "system": "System (lock, restart, shut down)",
}


def split_params(params_json: Optional[str]) -> Tuple[dict, List[str]]:
    """(the task's own parameters, the categories approved for it)."""
    import json

    try:
        data = json.loads(params_json or "{}")
    except ValueError:
        data = {}
    if not isinstance(data, dict):
        return {}, []
    grants = data.pop(GRANTS_KEY, [])
    return data, [g for g in grants if isinstance(g, str)] if isinstance(grants, list) else []


def plans_for(
    db: Session, user, device_id: int, command: str, action_id: Optional[str], params: Optional[dict]
) -> Tuple[List[Tuple[str, dict]], Optional[str]]:
    """([(label, plan)], note). The plans are what the task would run, built but never sent. note says why nothing could be worked out."""
    if action_id:
        from app.api import quick_actions

        spec = quick_actions._ACTIONS.get(action_id)
        if not spec:
            raise HTTPException(status_code=404, detail="Unknown action")
        label, plan = spec[4]({k: v for k, v in (params or {}).items() if isinstance(v, str)})
        return [(label, plan)], None

    text = (command or "").strip()
    if len(text) < 3:
        raise HTTPException(status_code=400, detail='Say what to run, for example "Open Chrome"')
    from app.agents import tool_planner
    from app.services import device_state_service, direct_tools

    state = device_state_service.get_state(db, device_id)
    direct = direct_tools.direct_plan(text, state, user.email)
    if isinstance(direct, dict):
        calls = [direct]
    elif direct is not None:
        return [(direct[0] if isinstance(direct[0], str) else text, direct[1])], None
    else:
        planned = tool_planner.in_app_call(text) or tool_planner.plan(db, user.id, text, "")
        if not planned or planned.get("type") != "calls":
            return [], "I could not tell exactly what this will do, so it is checked again each time it runs."
        calls = planned["calls"]
    plans = []
    for call in calls:
        try:
            plans.append(
                registry.build(call["tool"], call.get("arguments") or {}, {"state": state, "user_email": user.email})
            )
        except registry.ToolError:
            continue  # a step the registry will not build is refused at run time as well
    return plans, None


def analyse(db: Session, user, device_id: int, command: str, action_id: Optional[str], params: Optional[dict]) -> dict:
    """{"needs": [{category, label, risk, actions}], "blocked": [{category, label, actions}], "note": str | None}.
    needs: would ask the user when it runs. blocked: the user set that category to "Never allow", so it will not run."""
    plans, note = plans_for(db, user, device_id, command, action_id, params)
    needs, blocked = {}, {}
    for label, plan in plans:
        decision, category, risk, _mode = ps.policy_decision(db, user.id, plan)
        if decision == "allow":
            continue
        bucket = blocked if decision == "deny" else needs
        entry = bucket.setdefault(
            category,
            {"category": category, "label": CATEGORY_LABEL.get(category, category), "risk": risk, "actions": []},
        )
        if RISK_ORDER.get(risk, 0) > RISK_ORDER.get(entry["risk"], 0):
            entry["risk"] = risk
        if label not in entry["actions"]:
            entry["actions"].append(label)
    for entry in blocked.values():
        entry.pop("risk", None)
    return {"needs": list(needs.values()), "blocked": list(blocked.values()), "note": note}


def approved_categories(analysis: dict, asked: List[str]) -> List[str]:
    """Only categories this task really needs can be approved: the phone's list is checked against the server's own analysis."""
    needed = {n["category"] for n in analysis["needs"]}
    return sorted({c for c in asked if c in needed})
