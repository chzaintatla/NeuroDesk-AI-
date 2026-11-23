"""The user's defaults (PC, browser, browser profile per browser, screenshots after tasks) and the list of tools.

A default set here means NeuroDesk stops asking that question; clearing it (value null) makes it ask again.
"""

from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api import quick_actions as q
from app.api.deps import get_current_user, get_db
from app.database.models import Device, User
from app.services import selection_service as sel
from app.tools import registry

router = APIRouter(tags=["Preferences"])


class PreferenceIn(BaseModel):
    key: str = Field(max_length=60)
    value: Optional[str] = Field(default=None, max_length=200)


def _valid(db: Session, user: User, key: str, value: Optional[str]) -> None:
    if value is None:
        return
    if key == "preferred_browser" and value not in q._BROWSERS:
        raise HTTPException(status_code=400, detail="Choose chrome, edge, firefox or brave")
    if key == "preferred_device" and not (
        value.isdigit() and db.query(Device).filter(Device.id == int(value), Device.user_id == user.id).first()
    ):
        raise HTTPException(status_code=400, detail="That PC is not one of yours")
    if key in ("permission_notify_other_devices", "permission_notifications") and value not in ("on", "off"):
        raise HTTPException(status_code=400, detail=f"{key} is on or off")
    if key == "auto_screenshot" and value not in ("on", "off"):
        raise HTTPException(status_code=400, detail="auto_screenshot is on or off")
    if key in ("learn_habits", "remote_auto_approve") and value not in ("on", "off"):
        raise HTTPException(status_code=400, detail=f"{key} is on or off")
    if key.startswith(sel.PROFILE_PREF) and not q._PROFILE_OK.fullmatch(value):
        raise HTTPException(status_code=400, detail="That profile name has characters that are not allowed")


@router.get("/preferences")
def get_preferences(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    prefs = sel.all_prefs(db, user.id)
    prefs.setdefault("auto_screenshot", "on")
    return prefs


@router.put("/preferences")
def put_preference(body: PreferenceIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    key = body.key.strip()
    if key not in sel.PREF_KEYS and not (
        key.startswith(sel.PROFILE_PREF) and key[len(sel.PROFILE_PREF) :] in q._BROWSERS
    ):
        raise HTTPException(status_code=400, detail="Unknown preference")
    _valid(db, user, key, body.value)
    sel.set_pref(db, user.id, key, body.value)
    return get_preferences(user, db)


@router.get("/tools")
def list_tools(user: User = Depends(get_current_user)):
    """Everything NeuroDesk can do on a PC, with the arguments and risk of each tool."""
    return [
        {
            "name": t.name,
            "description": t.description,
            "risk": t.risk,
            "needs_browser": t.needs_browser,
            "params": {k: {"description": v.lstrip("*"), "required": v.startswith("*")} for k, v in t.params.items()},
        }
        for t in registry.REGISTRY.values()
    ]
