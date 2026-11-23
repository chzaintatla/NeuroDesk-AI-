"""Business rules of the web portal: roles, subscription lifecycle, entitlements, receipt/attachment storage, audit trail.

The API modules stay thin; everything that decides something lives here so the mobile app and the web portal get the
same answer.
"""

import hashlib
import json
import os
import re
import secrets
import time
from datetime import datetime, timedelta
from pathlib import Path
from typing import Optional

from fastapi import HTTPException, UploadFile
from sqlalchemy.orm import Session

from app.core.config import settings
from app.database.models import Notification, User
from app.database.portal_models import (
    PaymentRequest,
    PortalAuditLog,
    PortalSetting,
    Subscription,
    SubscriptionEvent,
    SubscriptionPlan,
)

ROLES = ("user", "support", "billing", "analyst", "admin", "superadmin")
STAFF_ROLES = (
    "support",
    "billing",
    "analyst",
    "admin",
    "superadmin",
)  # may enter the admin area; what they can do is decided by PERMISSIONS
ADMIN_ROLES = ("admin", "superadmin")
ALL_PERMS = (
    "users.read",
    "users.manage",
    "subscriptions.read",
    "subscriptions.manage",
    "plans.read",
    "plans.manage",
    "payments.read",
    "payments.manage",
    "support.read",
    "support.reply",
    "support.assign",
    "content.manage",
    "analytics.read",
    "system.monitor",
    "audit.read",
    "admin.manage",
)
PERMISSIONS = {
    "support": {"support.read", "support.reply", "support.assign"},
    "billing": {
        "payments.read",
        "payments.manage",
        "subscriptions.read",
        "subscriptions.manage",
        "plans.read",
        "plans.manage",
        "analytics.read",
    },
    "analyst": {"analytics.read", "system.monitor", "plans.read", "subscriptions.read"},
    "admin": set(ALL_PERMS) - {"admin.manage"},
    "superadmin": set(ALL_PERMS),
}
TICKET_ROLES = tuple(r for r, p in PERMISSIONS.items() if "support.read" in p)

MEDIA = Path(os.environ.get("MEDIA_DIR", "media")) / "portal"
MAX_UPLOAD = 5 * 1024 * 1024
_IMAGE_TYPES = {b"\xff\xd8\xff": "jpg", b"\x89PNG\r\n\x1a\n": "png"}
LIVE_STATUSES = ("active", "trialing")
PERIOD_DAYS = {"monthly": 30, "yearly": 365}

DEFAULT_BANK = {
    "account_title": "Muhammad Zain Ul Abidin",
    "bank_name": "NayaPay",
    "account_number": "03245914002",
    "iban": "",
    "instructions": "Send the exact plan amount to the account above, then upload a clear picture of the receipt. "
    "Your subscription is activated within 24 to 48 hours after an admin verifies the payment.",
    "verification_hours": "24-48",
}


# ---------------------------------------------------------------- roles
def admin_emails() -> set:
    return {e.strip().lower() for e in (settings.ADMIN_EMAILS or "").split(",") if e.strip()}


def role_of(user: User) -> str:
    """The role the server trusts. An address in ADMIN_EMAILS is always a super administrator (the bootstrap for the first
    admin); everything else comes from the database. A role sent by the browser is never read."""
    if user.email and user.email.lower() in admin_emails() and user.is_verified:
        return "superadmin"
    return user.role if user.role in ROLES else "user"


def perms_of(user: User) -> set:
    return PERMISSIONS.get(role_of(user), set())


def has_perm(user: User, name: str) -> bool:
    return name in perms_of(user)


def admin_unclaimed(db: Session) -> bool:
    """True until somebody has been made the first administrator (by ADMIN_EMAILS, by a role change, or by claiming)."""
    if admin_emails() or db.get(PortalSetting, "admin_claimed"):
        return False
    return db.query(User).filter(User.role.in_(ADMIN_ROLES)).count() == 0


# ---------------------------------------------------------------- audit / notifications / rate limit
def audit(db: Session, actor: User, action: str, target_type: str = "", target_id="", detail: str = "") -> None:
    db.add(
        PortalAuditLog(
            actor_id=actor.id,
            actor_email=actor.email,
            action=action,
            target_type=target_type,
            target_id=str(target_id),
            detail=(detail or "")[:1000],
        )
    )


def notify(db: Session, user_id: int, title: str, message: str, kind: str = "system") -> None:
    db.add(
        Notification(user_id=user_id, title=title, message=message, kind=kind, is_read=0, created_at=datetime.utcnow())
    )


_hits: dict = {}


def rate_limit(key: str, limit: int, seconds: int) -> None:
    now = time.time()
    recent = [t for t in _hits.get(key, []) if now - t < seconds]
    if len(recent) >= limit:
        raise HTTPException(status_code=429, detail="Too many requests. Please wait a while and try again.")
    recent.append(now)
    _hits[key] = recent


def clean_text(value: str, limit: int = 4000) -> str:
    """Strip HTML tags: the clients render plain text / Markdown, so markup typed by a user is never kept."""
    return re.sub(r"<[^>]*>", "", value or "").strip()[:limit]


# ---------------------------------------------------------------- files
async def save_image(upload: UploadFile, folder: str) -> tuple:
    """Validates a JPEG/PNG by its first bytes (not the name the browser claims) and stores it under a random name.
    Returns (stored file name, sha256, original name)."""
    data = await upload.read(MAX_UPLOAD + 1)
    if len(data) > MAX_UPLOAD:
        raise HTTPException(status_code=413, detail="That picture is too large (5 MB at most).")
    ext = next((e for magic, e in _IMAGE_TYPES.items() if data.startswith(magic)), None)
    if ext is None:
        raise HTTPException(status_code=415, detail="Attach a JPEG or PNG picture.")
    target = MEDIA / folder
    target.mkdir(parents=True, exist_ok=True)
    name = f"{secrets.token_hex(12)}.{ext}"
    (target / name).write_bytes(data)
    return name, hashlib.sha256(data).hexdigest(), os.path.basename(upload.filename or "picture")[:80]


def file_path(folder: str, name: Optional[str]) -> Path:
    if not name or name != os.path.basename(name):
        raise HTTPException(status_code=404, detail="Not found")
    path = MEDIA / folder / name
    if not path.is_file():
        raise HTTPException(status_code=404, detail="Not found")
    return path


# ---------------------------------------------------------------- settings
def get_setting(db: Session, key: str, default: dict) -> dict:
    row = db.get(PortalSetting, key)
    if not row or not row.value:
        return dict(default)
    try:
        return {**default, **json.loads(row.value)}
    except ValueError:
        return dict(default)


def set_setting(db: Session, key: str, value: dict) -> None:
    row = db.get(PortalSetting, key) or PortalSetting(key=key)
    row.value = json.dumps(value)
    db.add(row)


# ---------------------------------------------------------------- plans
def plan_terms(plan: SubscriptionPlan) -> dict:
    """The terms a customer is promised. Stored with the subscription so editing the plan later never changes them."""
    return {
        "plan_id": plan.id,
        "slug": plan.slug,
        "name": plan.name,
        "version": plan.version,
        "currency": plan.currency,
        "price_monthly_cents": plan.price_monthly_cents,
        "price_yearly_cents": plan.price_yearly_cents,
        "max_devices": plan.max_devices,
        "ai_requests_per_month": plan.ai_requests_per_month,
        "automation_tasks_per_month": plan.automation_tasks_per_month,
        "storage_mb": plan.storage_mb,
        "browser_automation": bool(plan.browser_automation),
        "support_level": plan.support_level,
        "features": json.loads(plan.features_json or "[]"),
    }


def plan_out(plan: SubscriptionPlan) -> dict:
    return {
        **plan_terms(plan),
        "id": plan.id,
        "description": plan.description,
        "trial_days": plan.trial_days,
        "is_featured": bool(plan.is_featured),
        "is_active": bool(plan.is_active),
        "is_archived": bool(plan.is_archived),
        "sort_order": plan.sort_order,
    }


def price_for(plan: SubscriptionPlan, cycle: str) -> int:
    if cycle == "monthly":
        return plan.price_monthly_cents or 0
    if cycle == "yearly" and plan.price_yearly_cents is not None:
        return plan.price_yearly_cents
    raise HTTPException(status_code=400, detail="That billing cycle is not offered for this plan.")


# ---------------------------------------------------------------- subscriptions
def log_event(db: Session, sub: Subscription, event: str, detail: str = "", actor: Optional[User] = None) -> None:
    db.add(
        SubscriptionEvent(
            subscription_id=sub.id,
            user_id=sub.user_id,
            event=event,
            detail=detail[:500],
            actor_id=actor.id if actor else None,
        )
    )


def current_subscription(db: Session, user_id: int) -> Optional[Subscription]:
    """The user's live subscription. A period that has run out is closed here, so expiry never depends on a background job."""
    now = datetime.utcnow()
    subs = (
        db.query(Subscription)
        .filter(Subscription.user_id == user_id, Subscription.status.in_(LIVE_STATUSES + ("suspended",)))
        .order_by(Subscription.id.desc())
        .all()
    )
    live = None
    for s in subs:
        if s.status in LIVE_STATUSES and s.current_period_end and s.current_period_end < now:
            s.status = "expired"
            log_event(db, s, "expired", "The paid period ended.")
            notify(
                db,
                user_id,
                "Subscription expired",
                "Your subscription has ended. Renew it to keep using the paid features.",
                "subscription",
            )
            continue
        live = live or s
    db.commit()
    return live


def activate(
    db: Session,
    user_id: int,
    plan: SubscriptionPlan,
    cycle: str,
    *,
    status: str = "active",
    days: Optional[int] = None,
    complimentary: bool = False,
    actor: Optional[User] = None,
    detail: str = "",
) -> Subscription:
    """Starts a subscription, or renews the current one when it is the same plan (the new period begins when the old ends).
    A different plan replaces the current subscription, whose terms stay as a closed record."""
    now = datetime.utcnow()
    length = timedelta(days=days if days is not None else PERIOD_DAYS[cycle])
    existing = current_subscription(db, user_id)
    if existing and existing.plan_id == plan.id and existing.status == "active" and status == "active":
        start = max(now, existing.current_period_end or now)
        existing.current_period_start = existing.current_period_start or start
        existing.current_period_end = start + length
        existing.cancel_at_period_end = False
        log_event(db, existing, "renewed", detail or f"{cycle} period added", actor)
        return existing
    if existing:
        existing.status = "cancelled"
        existing.cancelled_at = now
        log_event(db, existing, "replaced", f"Replaced by the {plan.name} plan.", actor)
    sub = Subscription(
        user_id=user_id,
        plan_id=plan.id,
        status=status,
        billing_cycle=cycle,
        started_at=now,
        current_period_start=now,
        current_period_end=now + length,
        is_complimentary=complimentary,
        plan_snapshot_json=json.dumps(plan_terms(plan)),
    )
    db.add(sub)
    db.flush()
    log_event(db, sub, "started" if status == "active" else status, detail or f"{plan.name} ({cycle})", actor)
    return sub


def subscription_out(sub: Subscription, plan: Optional[SubscriptionPlan]) -> dict:
    return {
        "id": sub.id,
        "status": sub.status,
        "billing_cycle": sub.billing_cycle,
        "plan_id": sub.plan_id,
        "plan_name": (json.loads(sub.plan_snapshot_json or "{}").get("name") or (plan.name if plan else "")),
        "started_at": _iso(sub.started_at),
        "current_period_start": _iso(sub.current_period_start),
        "current_period_end": _iso(sub.current_period_end),
        "cancel_at_period_end": bool(sub.cancel_at_period_end),
        "cancelled_at": _iso(sub.cancelled_at),
        "is_complimentary": bool(sub.is_complimentary),
        "terms": json.loads(sub.plan_snapshot_json or "{}"),
    }


def _iso(d: Optional[datetime]) -> Optional[str]:
    return d.isoformat() + "Z" if d else None


# ---------------------------------------------------------------- entitlements
def entitlements(db: Session, user: User) -> dict:
    """What this account may use, from the terms stored with its live subscription. An account with no subscription keeps
    the app exactly as it works today (no portal limits); the limits below apply to subscribers."""
    from app.database.models import Device

    sub = current_subscription(db, user.id)
    devices_used = db.query(Device).filter(Device.user_id == user.id, Device.revoked_at.is_(None)).count()
    if not sub:
        return {
            "subscribed": False,
            "plan": None,
            "max_devices": None,
            "devices_used": devices_used,
            "ai_requests_per_month": None,
            "automation_tasks_per_month": None,
            "storage_mb": None,
            "browser_automation": True,
            "support_level": "standard",
        }
    t = json.loads(sub.plan_snapshot_json or "{}")
    return {
        "subscribed": True,
        "plan": t.get("name"),
        "status": sub.status,
        "max_devices": t.get("max_devices"),
        "devices_used": devices_used,
        "ai_requests_per_month": t.get("ai_requests_per_month"),
        "automation_tasks_per_month": t.get("automation_tasks_per_month"),
        "storage_mb": t.get("storage_mb"),
        "browser_automation": t.get("browser_automation", True),
        "support_level": t.get("support_level", "standard"),
    }


def device_limit_reached(db: Session, user: User) -> bool:
    e = entitlements(db, user)
    return bool(e["subscribed"] and e["max_devices"] is not None and e["devices_used"] >= e["max_devices"])


# ---------------------------------------------------------------- payments
def next_invoice_number(db: Session) -> str:
    n = db.query(PaymentRequest).filter(PaymentRequest.invoice_number.isnot(None)).count() + 1
    while (
        db.query(PaymentRequest).filter(PaymentRequest.invoice_number == f"ND-{datetime.utcnow():%Y}-{n:05d}").first()
    ):
        n += 1
    return f"ND-{datetime.utcnow():%Y}-{n:05d}"


def payment_out(p: PaymentRequest, plan_name: str = "", user: Optional[User] = None) -> dict:
    out = {
        "id": p.id,
        "plan_id": p.plan_id,
        "plan_name": plan_name or json.loads(p.plan_snapshot_json or "{}").get("name", ""),
        "billing_cycle": p.billing_cycle,
        "amount_cents": p.amount_cents,
        "currency": p.currency,
        "method": p.method,
        "transaction_ref": p.transaction_ref,
        "payer_name": p.payer_name,
        "status": p.status,
        "invoice_number": p.invoice_number,
        "reject_reason": p.reject_reason,
        "created_at": _iso(p.created_at),
        "reviewed_at": _iso(p.reviewed_at),
    }
    if user:
        out["user"] = {"id": user.id, "name": user.name, "email": user.email}
    return out
