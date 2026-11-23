"""Saved details for future forms, and form templates.

The user saves a detail on purpose ("save for forms: Phone number: +92 300 1234567") or says "save my details" after a form.
Each item can be viewed, changed, deleted, and shows where it came from. Items that look like ID numbers or bank details
are marked sensitive and are never filled without asking each time. Nothing is ever invented: a field with no saved
detail stays empty and is asked for.

A template remembers what a recurring form asked (which labels the saved details answered, which documents it wanted),
never the answers. Using it still re-reads the current form, lets the user review everything and needs a new approval."""

import json
import re
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import FormProfileItem, FormTemplate, User

SENSITIVE = re.compile(
    r"passport|national id|\bcnic\b|\bssn\b|social security|driver.?s licen[cs]e|tax id|\bnic\b|iban|bank|account number|card|password|"
    r"cvv|pin code|date of birth|\bdob\b|birth ?date|salary|religion|ethnic",
    re.I,
)
MAX_ITEMS = 80
_SYN = {
    "name": ("full name", "name", "your name", "applicant name", "candidate name"),
    "email": ("email", "e mail", "email address", "mail"),
    "phone": ("phone", "phone number", "mobile", "mobile number", "contact number", "telephone", "cell"),
    "city": ("city", "town"),
    "address": ("address", "street address", "home address"),
    "linkedin": ("linkedin", "linkedin profile", "linkedin url"),
    "github": ("github", "github profile"),
    "university": ("university", "school", "college", "institution"),
}


def _norm(s: str) -> str:
    return re.sub(r"[^a-z0-9]+", " ", (s or "").lower()).strip()


def _group(label: str) -> Optional[str]:
    n = _norm(label).rstrip(" *")
    for g, words in _SYN.items():
        if n in words:
            return g
    return None


def items(db: Session, user: User) -> list:
    return db.query(FormProfileItem).filter(FormProfileItem.user_id == user.id).order_by(FormProfileItem.label).all()


def item_out(i: FormProfileItem, reveal: bool = True) -> dict:
    return {
        "id": i.id,
        "label": i.label,
        "value": i.value if reveal and not i.sensitive else ("(sensitive, hidden)" if i.sensitive else i.value),
        "source": i.source,
        "sensitive": bool(i.sensitive),
        "allow_auto_use": bool(i.allow_auto_use),
        "updated_at": i.updated_at.isoformat() + "Z" if i.updated_at else None,
    }


def upsert(
    db: Session,
    user: User,
    label: str,
    value: str,
    source: str = "user",
    sensitive: Optional[bool] = None,
    allow_auto_use: Optional[bool] = None,
) -> FormProfileItem:
    label, value = (label or "").strip()[:80], (value or "").strip()[:2000]
    if not label or not value:
        raise ValueError("A saved detail needs a label and a value.")
    key = _norm(label)
    sens = bool(SENSITIVE.search(label)) if sensitive is None else sensitive
    it = db.query(FormProfileItem).filter(FormProfileItem.user_id == user.id, FormProfileItem.item_key == key).first()
    if it is None:
        if db.query(FormProfileItem).filter(FormProfileItem.user_id == user.id).count() >= MAX_ITEMS:
            raise ValueError(f"At most {MAX_ITEMS} details can be saved. Delete one first.")
        it = FormProfileItem(user_id=user.id, item_key=key, label=label)
        db.add(it)
    it.value, it.source, it.sensitive = value, source[:80], sens
    it.allow_auto_use = (
        (not sens) if allow_auto_use is None else (allow_auto_use and not sens)
    )  # sensitive: always asked
    it.updated_at = datetime.utcnow()
    db.commit()
    db.refresh(it)
    return it


def delete(db: Session, user: User, label_or_id) -> int:
    q = db.query(FormProfileItem).filter(FormProfileItem.user_id == user.id)
    if str(label_or_id).isdigit():
        rows = q.filter(FormProfileItem.id == int(label_or_id)).all()
    else:
        rows = q.filter(FormProfileItem.item_key == _norm(str(label_or_id))).all()
    for r in rows:
        db.delete(r)
    db.commit()
    return len(rows)


def match(saved: list, field_label: str) -> tuple:
    """(item, "exact" | "semantic") for a form label: the same words, or the same kind of detail (name, email, phone…)."""
    want = _norm(field_label).rstrip(" *")
    if not want:
        return None, None
    for it in saved:
        if it.item_key == want:
            return it, "exact"
    g = _group(field_label)
    if g:
        hits = [it for it in saved if _group(it.label) == g]
        if len(hits) == 1:
            return hits[0], "semantic"
    return None, None


def apply_saved(db: Session, user: User, fields: list, set_value) -> dict:
    """Proposes saved details for empty fields. Non-sensitive items the user allowed are used (and listed in chat as coming
    from the saved details); sensitive ones are only offered. set_value(field, value, confidence) writes a proposal."""
    saved = items(db, user)
    used, offered = [], []
    for f in fields:
        if f.field_type == "file":
            continue
        it, conf = match(saved, f.label)
        if it is None:
            continue
        if it.sensitive or not it.allow_auto_use:
            offered.append((f, it))
            continue
        set_value(f, it.value, conf)
        used.append((f, it))
    return {"used": used, "offered": offered}


# ---------------------------------------------------------------- templates

_DOC_BY_LABEL = [
    ("cv", r"\bcv\b|resume|curriculum"),
    ("cover_letter", r"cover letter|motivation"),
    ("transcript", r"transcript|marksheet"),
    ("certificate", r"certificat|diploma|degree"),
]


def doc_type_for(label: str) -> Optional[str]:
    for t, rx in _DOC_BY_LABEL:
        if re.search(rx, label or "", re.I):
            return t
    return None


def save_template(db: Session, user: User, name: str, domain: str, fields: list, saved_keys: dict) -> FormTemplate:
    """fields: FormField rows of the session; saved_keys: {field stable_key: vault item key} for details that came from the vault."""
    maps = []
    for f in fields:
        if f.field_type == "file":
            maps.append({"label": f.label.rstrip(" *"), "doc_type": doc_type_for(f.label)})
        elif f.stable_key in saved_keys:
            maps.append({"label": f.label.rstrip(" *"), "vault_key": saved_keys[f.stable_key]})
    name = (name or domain or "form").strip()[:60]
    t = db.query(FormTemplate).filter(
        FormTemplate.user_id == user.id, FormTemplate.name == name
    ).first() or FormTemplate(user_id=user.id, name=name)
    t.domain, t.mappings_json = domain, json.dumps(maps, ensure_ascii=False)
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


def templates_for(db: Session, user: User, domain: Optional[str] = None) -> list:
    q = db.query(FormTemplate).filter(FormTemplate.user_id == user.id)
    if domain:
        q = q.filter(FormTemplate.domain == domain)
    return q.order_by(FormTemplate.id.desc()).all()


def template_out(t: FormTemplate) -> dict:
    return {
        "id": t.id,
        "name": t.name,
        "domain": t.domain,
        "mappings": json.loads(t.mappings_json or "[]"),
        "created_at": t.created_at.isoformat() + "Z" if t.created_at else None,
    }
