"""Staff side of the web portal. Every route checks the caller's role on the server (portal_deps); support agents reach the
ticket routes only, administrators everything except changing roles (super administrator).

Payments are verified here by a person comparing the receipt with the bank account. A subscription is never activated by
anything the customer sends, and there is no endpoint that sets a payment's status to an arbitrary value."""

import json
import re
from collections import Counter
from datetime import datetime, timedelta
from typing import Optional

from fastapi import APIRouter, BackgroundTasks, Depends, File, Form, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field
from sqlalchemy import func, or_, text
from sqlalchemy.orm import Session

from app.api.deps import get_db
from app.api.portal import TICKET_PRIORITIES, TICKET_STATUSES, _iso, message_out, page_of, _ticket_card
from app.api.portal_deps import perm, require_super
from app.database.models import Device, User
from app.database.portal_models import (
    Announcement,
    DocArticle,
    DocCategory,
    Faq,
    PaymentRequest,
    PortalAuditLog,
    Subscription,
    SubscriptionPlan,
    SupportTicket,
    TicketMessage,
    UserFeedback,
)
from app.services import portal_service as ps

router = APIRouter(prefix="/portal/admin", tags=["Portal admin"])


def _slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", (text or "").lower()).strip("-")[:80] or "item"


# ------------------------------------------------------------------ dashboard
def _month(d: datetime) -> str:
    return d.strftime("%Y-%m")


def _last_months(n: int = 6) -> list:
    now, out = datetime.utcnow().replace(day=1), []
    for i in range(n - 1, -1, -1):
        y, m = now.year, now.month - i
        while m <= 0:
            m += 12
            y -= 1
        out.append(f"{y}-{m:02d}")
    return out


@router.get("/stats")
def stats(db: Session = Depends(get_db), admin: User = Depends(perm("analytics.read"))):
    users = db.query(User).all()
    subs = db.query(Subscription).all()
    pays = db.query(PaymentRequest).all()
    tickets = db.query(SupportTicket).all()
    months = _last_months()
    reg = Counter(_month(u.created_at) for u in users if u.created_at)
    paid = [p for p in pays if p.status == "approved"]
    revenue_m = Counter()
    for p in paid:
        revenue_m[_month(p.reviewed_at or p.created_at)] += p.amount_cents
    plan_names = {p.id: p.name for p in db.query(SubscriptionPlan).all()}
    live = [s for s in subs if s.status in ps.LIVE_STATUSES]
    mrr = 0
    for s in live:
        if s.is_complimentary or s.status == "trialing":
            continue
        t = json.loads(s.plan_snapshot_json or "{}")
        mrr += (
            (t.get("price_monthly_cents") or 0)
            if s.billing_cycle == "monthly"
            else round((t.get("price_yearly_cents") or 0) / 12)
        )
    since = datetime.utcnow() - timedelta(minutes=5)
    devices = db.query(Device).filter(Device.revoked_at.is_(None)).all()
    sub_growth = Counter(_month(s.created_at) for s in subs if s.created_at)
    return {
        "users": {
            "total": len(users),
            "active": sum(1 for u in users if (u.status or "active") == "active"),
            "suspended": sum(1 for u in users if u.status == "suspended"),
        },
        "subscriptions": {
            "active": sum(1 for s in subs if s.status == "active"),
            "trialing": sum(1 for s in subs if s.status == "trialing"),
            "expired": sum(1 for s in subs if s.status == "expired"),
            "cancelled": sum(1 for s in subs if s.status == "cancelled"),
        },
        "payments": {
            "total": len(pays),
            "approved": len(paid),
            "pending": sum(1 for p in pays if p.status == "pending"),
            "rejected": sum(1 for p in pays if p.status == "rejected"),
        },
        "revenue_cents": sum(p.amount_cents for p in paid),
        "mrr_cents": mrr,
        "currency": "USD",
        "tickets": {
            "open": sum(1 for t in tickets if t.status not in ("resolved", "closed")),
            "awaiting_response": sum(1 for t in tickets if t.status in ("open", "waiting_support")),
        },
        "devices": {
            "total": len(devices),
            "seen_last_5_min": sum(1 for d in devices if d.last_seen and d.last_seen >= since),
        },
        "charts": {
            "registrations": [{"label": m, "value": reg.get(m, 0)} for m in months],
            "subscriptions_started": [{"label": m, "value": sub_growth.get(m, 0)} for m in months],
            "revenue_cents": [{"label": m, "value": revenue_m.get(m, 0)} for m in months],
            "plan_distribution": [
                {"label": n, "value": c} for n, c in Counter(plan_names.get(s.plan_id, "?") for s in live).items()
            ],
            "payment_status": [{"label": k, "value": v} for k, v in Counter(p.status for p in pays).items()],
            "ticket_status": [{"label": k, "value": v} for k, v in Counter(t.status for t in tickets).items()],
        },
        "note": "Revenue counts bank transfers an admin approved. Monthly recurring revenue excludes trials and complimentary plans.",
    }


# ------------------------------------------------------------------ users
def _user_card(u: User, sub: Optional[Subscription] = None, plan_name: str = "") -> dict:
    return {
        "id": u.id,
        "name": u.name,
        "email": u.email,
        "role": ps.role_of(u),
        "status": u.status or "active",
        "verified": bool(u.is_verified),
        "created_at": _iso(u.created_at),
        "subscription": {"status": sub.status, "plan": plan_name} if sub else None,
    }


@router.get("/users")
def users(
    q: str = "",
    status: Optional[str] = None,
    role: Optional[str] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    admin: User = Depends(perm("users.read")),
):
    query = db.query(User)
    if q.strip():
        like = f"%{q.strip()}%"
        query = query.filter(or_(User.email.ilike(like), User.name.ilike(like)))
    if status:
        query = query.filter(User.status == status)
    if role:
        query = query.filter(User.role == role)
    total, rows = page_of(query.order_by(User.id.desc()), max(page, 1), page_size)
    plan_names = {p.id: p.name for p in db.query(SubscriptionPlan).all()}
    out = []
    for u in rows:
        sub = (
            db.query(Subscription)
            .filter(Subscription.user_id == u.id, Subscription.status.in_(ps.LIVE_STATUSES))
            .order_by(Subscription.id.desc())
            .first()
        )
        out.append(_user_card(u, sub, plan_names.get(sub.plan_id, "") if sub else ""))
    return {"total": total, "page": page, "page_size": page_size, "items": out}


@router.get("/users/{user_id}")
def user_detail(user_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("users.read"))):
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(status_code=404, detail="User not found")
    sub = ps.current_subscription(db, u.id)
    devices = db.query(Device).filter(Device.user_id == u.id).all()
    pays = (
        db.query(PaymentRequest)
        .filter(PaymentRequest.user_id == u.id)
        .order_by(PaymentRequest.id.desc())
        .limit(20)
        .all()
    )
    tickets = (
        db.query(SupportTicket).filter(SupportTicket.user_id == u.id).order_by(SupportTicket.id.desc()).limit(20).all()
    )
    return {
        **_user_card(
            u, sub, sub.plan_snapshot_json and json.loads(sub.plan_snapshot_json).get("name", "") if sub else ""
        ),
        "subscription_detail": ps.subscription_out(sub, db.get(SubscriptionPlan, sub.plan_id)) if sub else None,
        "devices": [
            {
                "id": d.id,
                "name": d.device_name,
                "os": d.os,
                "status": d.status,
                "last_seen": _iso(d.last_seen),
                "revoked": d.revoked_at is not None,
            }
            for d in devices
        ],
        "payments": [ps.payment_out(p) for p in pays],
        "tickets": [_ticket_card(t) for t in tickets],
    }


class ReasonIn(BaseModel):
    reason: str = Field("", max_length=500)


def _target(db: Session, user_id: int, admin: User) -> User:
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(status_code=404, detail="User not found")
    if u.id == admin.id:
        raise HTTPException(status_code=400, detail="You cannot do this to your own account.")
    if ps.role_of(u) == "superadmin" and ps.role_of(admin) != "superadmin":
        raise HTTPException(status_code=403, detail="Only a super administrator can do this to a super administrator.")
    return u


@router.post("/users/{user_id}/suspend")
def suspend(user_id: int, body: ReasonIn, db: Session = Depends(get_db), admin: User = Depends(perm("users.manage"))):
    u = _target(db, user_id, admin)
    u.status = "suspended"
    ps.audit(db, admin, "user.suspend", "user", u.id, body.reason)
    db.commit()
    return _user_card(u)


@router.post("/users/{user_id}/reactivate")
def reactivate(
    user_id: int, body: ReasonIn, db: Session = Depends(get_db), admin: User = Depends(perm("users.manage"))
):
    u = _target(db, user_id, admin)
    u.status = "active"
    ps.audit(db, admin, "user.reactivate", "user", u.id, body.reason)
    db.commit()
    return _user_card(u)


@router.post("/users/{user_id}/revoke-devices")
def revoke_devices(
    user_id: int, body: ReasonIn, db: Session = Depends(get_db), admin: User = Depends(perm("users.manage"))
):
    u = _target(db, user_id, admin)
    now, n = datetime.utcnow(), 0
    for d in db.query(Device).filter(Device.user_id == u.id, Device.revoked_at.is_(None)).all():
        d.revoked_at, d.token_hash, d.status = now, None, "offline"
        n += 1
    ps.audit(db, admin, "user.revoke_devices", "user", u.id, f"{n} devices. {body.reason}")
    db.commit()
    return {"revoked": n}


@router.post("/users/{user_id}/reset-password")
def reset_password(
    user_id: int,
    background: BackgroundTasks,
    db: Session = Depends(get_db),
    admin: User = Depends(perm("users.manage")),
):
    """Sends the user the normal reset code by e-mail (the existing mechanism). The admin never sees or sets a password."""
    from app.services.email_service import send_verification_email
    from app.services.otp_service import issue_otp

    u = _target(db, user_id, admin)
    code = issue_otp(u, "reset")
    ps.audit(db, admin, "user.reset_password", "user", u.id)
    db.commit()
    background.add_task(send_verification_email, u.email, code, "reset")
    return {"sent_to": u.email}


class RoleIn(BaseModel):
    role: str


@router.put("/users/{user_id}/role")
def set_role(user_id: int, body: RoleIn, db: Session = Depends(get_db), admin: User = Depends(require_super)):
    if body.role not in ps.ROLES:
        raise HTTPException(status_code=400, detail="Unknown role.")
    u = _target(db, user_id, admin)
    if u.email.lower() in ps.admin_emails():
        raise HTTPException(
            status_code=409, detail="This account's role is fixed by the server configuration (ADMIN_EMAILS)."
        )
    old, u.role = ps.role_of(u), body.role
    ps.audit(db, admin, "user.role", "user", u.id, f"{old} -> {body.role}")
    db.commit()
    return _user_card(u)


@router.get("/staff")
def staff(db: Session = Depends(get_db), user: User = Depends(perm("support.read"))):
    rows = db.query(User).filter(User.role.in_(ps.TICKET_ROLES)).all()
    emails = ps.admin_emails()
    extra = db.query(User).filter(func.lower(User.email).in_(emails)).all() if emails else []
    seen = {u.id: u for u in rows + extra}
    return [{"id": u.id, "name": u.name, "email": u.email, "role": ps.role_of(u)} for u in seen.values()]


# ------------------------------------------------------------------ plans
class PlanIn(BaseModel):
    name: str = Field(..., max_length=60)
    slug: Optional[str] = None
    description: str = Field("", max_length=500)
    price_monthly_cents: int = Field(..., ge=0, le=10_000_000)
    price_yearly_cents: Optional[int] = Field(None, ge=0, le=100_000_000)
    currency: str = Field("USD", min_length=3, max_length=3)
    trial_days: int = Field(0, ge=0, le=90)
    features: list[str] = []
    max_devices: int = Field(1, ge=1, le=1000)
    ai_requests_per_month: Optional[int] = Field(None, ge=0)
    automation_tasks_per_month: Optional[int] = Field(None, ge=0)
    storage_mb: Optional[int] = Field(None, ge=0)
    browser_automation: bool = True
    support_level: str = Field("standard", pattern="^(standard|priority)$")
    is_featured: bool = False
    is_active: bool = True
    sort_order: int = 0


_TERMS = (
    "price_monthly_cents",
    "price_yearly_cents",
    "max_devices",
    "ai_requests_per_month",
    "automation_tasks_per_month",
    "storage_mb",
    "browser_automation",
    "support_level",
    "features_json",
    "trial_days",
)


def _apply_plan(plan: SubscriptionPlan, data: PlanIn) -> None:
    d = data.model_dump()
    d["features_json"] = json.dumps([ps.clean_text(f, 120) for f in d.pop("features") if f.strip()])
    d.pop("slug")
    d["name"], d["description"], d["currency"] = (
        ps.clean_text(d["name"], 60),
        ps.clean_text(d["description"], 500),
        d["currency"].upper(),
    )
    changed = plan.id is not None and any(getattr(plan, k) != d[k] for k in _TERMS)
    for k, v in d.items():
        setattr(plan, k, v)
    if changed:
        plan.version = (
            plan.version or 1
        ) + 1  # existing subscriptions keep their stored terms; only new ones get this version
    plan.updated_at = datetime.utcnow()


@router.get("/plans")
def admin_plans(db: Session = Depends(get_db), admin: User = Depends(perm("plans.read"))):
    return [
        ps.plan_out(p)
        for p in db.query(SubscriptionPlan).order_by(SubscriptionPlan.sort_order, SubscriptionPlan.id).all()
    ]


@router.post("/plans", status_code=201)
def create_plan(body: PlanIn, db: Session = Depends(get_db), admin: User = Depends(perm("plans.manage"))):
    slug = _slug(body.slug or body.name)
    if db.query(SubscriptionPlan).filter(SubscriptionPlan.slug == slug).first():
        raise HTTPException(status_code=409, detail="A plan with this name already exists.")
    plan = SubscriptionPlan(slug=slug)
    _apply_plan(plan, body)
    db.add(plan)
    db.flush()
    ps.audit(db, admin, "plan.create", "plan", plan.id, plan.name)
    db.commit()
    return ps.plan_out(plan)


@router.put("/plans/{plan_id}")
def update_plan(plan_id: int, body: PlanIn, db: Session = Depends(get_db), admin: User = Depends(perm("plans.manage"))):
    plan = db.get(SubscriptionPlan, plan_id)
    if not plan:
        raise HTTPException(status_code=404, detail="Plan not found")
    _apply_plan(plan, body)
    ps.audit(db, admin, "plan.update", "plan", plan.id, f"{plan.name} v{plan.version}")
    db.commit()
    return ps.plan_out(plan)


@router.post("/plans/{plan_id}/archive")
def archive_plan(plan_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("plans.manage"))):
    plan = db.get(SubscriptionPlan, plan_id)
    if not plan:
        raise HTTPException(status_code=404, detail="Plan not found")
    plan.is_archived, plan.is_active = True, False
    ps.audit(db, admin, "plan.archive", "plan", plan.id, plan.name)
    db.commit()
    return ps.plan_out(plan)


# ------------------------------------------------------------------ subscriptions
def _sub_row(db: Session, s: Subscription) -> dict:
    u = db.get(User, s.user_id)
    return {
        **ps.subscription_out(s, db.get(SubscriptionPlan, s.plan_id)),
        "user": {"id": u.id, "name": u.name, "email": u.email} if u else None,
    }


@router.get("/subscriptions")
def subscriptions(
    q: str = "",
    status: Optional[str] = None,
    plan_id: Optional[int] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    admin: User = Depends(perm("subscriptions.read")),
):
    query = db.query(Subscription)
    if status:
        query = query.filter(Subscription.status == status)
    if plan_id:
        query = query.filter(Subscription.plan_id == plan_id)
    if q.strip():
        like = f"%{q.strip()}%"
        query = query.join(User, User.id == Subscription.user_id).filter(
            or_(User.email.ilike(like), User.name.ilike(like))
        )
    total, rows = page_of(query.order_by(Subscription.id.desc()), max(page, 1), page_size)
    return {"total": total, "page": page, "page_size": page_size, "items": [_sub_row(db, s) for s in rows]}


class GrantIn(BaseModel):
    user_id: int
    plan_id: int
    billing_cycle: str = "monthly"
    days: int = Field(30, ge=1, le=3650)
    reason: str = Field(..., min_length=3, max_length=500)


@router.post("/subscriptions/grant", status_code=201)
def grant(body: GrantIn, db: Session = Depends(get_db), admin: User = Depends(perm("subscriptions.manage"))):
    u, plan = db.get(User, body.user_id), db.get(SubscriptionPlan, body.plan_id)
    if not u or not plan:
        raise HTTPException(status_code=404, detail="User or plan not found")
    sub = ps.activate(
        db,
        u.id,
        plan,
        body.billing_cycle if body.billing_cycle in ps.PERIOD_DAYS else "monthly",
        days=body.days,
        complimentary=True,
        actor=admin,
        detail=f"Complimentary: {body.reason}",
    )
    ps.audit(
        db,
        admin,
        "subscription.grant",
        "subscription",
        sub.id,
        f"user {u.id}, {plan.name}, {body.days} days. {body.reason}",
    )
    ps.notify(
        db, u.id, "Subscription granted", f"You now have the {plan.name} plan for {body.days} days.", "subscription"
    )
    db.commit()
    return _sub_row(db, sub)


class ExtendIn(BaseModel):
    days: int = Field(..., ge=1, le=3650)
    reason: str = Field(..., min_length=3, max_length=500)


@router.post("/subscriptions/{sub_id}/extend")
def extend(
    sub_id: int, body: ExtendIn, db: Session = Depends(get_db), admin: User = Depends(perm("subscriptions.manage"))
):
    s = db.get(Subscription, sub_id)
    if not s or s.status not in ps.LIVE_STATUSES:
        raise HTTPException(status_code=404, detail="No live subscription with this id.")
    s.current_period_end = (s.current_period_end or datetime.utcnow()) + timedelta(days=body.days)
    ps.log_event(db, s, "extended", f"+{body.days} days. {body.reason}", admin)
    ps.audit(db, admin, "subscription.extend", "subscription", s.id, f"+{body.days} days. {body.reason}")
    ps.notify(
        db, s.user_id, "Subscription extended", f"Your subscription was extended by {body.days} days.", "subscription"
    )
    db.commit()
    return _sub_row(db, s)


@router.post("/subscriptions/{sub_id}/cancel")
def admin_cancel(
    sub_id: int, body: ReasonIn, db: Session = Depends(get_db), admin: User = Depends(perm("subscriptions.manage"))
):
    s = db.get(Subscription, sub_id)
    if not s or s.status not in ps.LIVE_STATUSES:
        raise HTTPException(status_code=404, detail="No live subscription with this id.")
    if len(body.reason.strip()) < 3:
        raise HTTPException(status_code=400, detail="Give a reason.")
    s.status, s.cancelled_at = "cancelled", datetime.utcnow()
    ps.log_event(db, s, "cancelled_by_admin", body.reason, admin)
    ps.audit(db, admin, "subscription.cancel", "subscription", s.id, body.reason)
    ps.notify(
        db,
        s.user_id,
        "Subscription cancelled",
        "Your subscription was cancelled by an administrator. Contact support if you have questions.",
        "subscription",
    )
    db.commit()
    return _sub_row(db, s)


# ------------------------------------------------------------------ payments
def _pay_row(db: Session, p: PaymentRequest) -> dict:
    return ps.payment_out(p, user=db.get(User, p.user_id))


@router.get("/payments")
def payments(
    q: str = "",
    status: Optional[str] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    admin: User = Depends(perm("payments.read")),
):
    query = db.query(PaymentRequest)
    if status:
        query = query.filter(PaymentRequest.status == status)
    if q.strip():
        like = f"%{q.strip()}%"
        query = query.join(User, User.id == PaymentRequest.user_id).filter(
            or_(
                User.email.ilike(like),
                User.name.ilike(like),
                PaymentRequest.transaction_ref.ilike(like),
                PaymentRequest.invoice_number.ilike(like),
            )
        )
    total, rows = page_of(query.order_by(PaymentRequest.id.desc()), max(page, 1), page_size)
    return {"total": total, "page": page, "page_size": page_size, "items": [_pay_row(db, p) for p in rows]}


@router.get("/payments/{payment_id}/receipt")
def payment_receipt(payment_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("payments.read"))):
    p = db.get(PaymentRequest, payment_id)
    if not p:
        raise HTTPException(status_code=404, detail="Payment not found")
    return FileResponse(ps.file_path("receipts", p.receipt_file))


@router.post("/payments/{payment_id}/approve")
def approve(payment_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("payments.manage"))):
    """The admin has compared the receipt with the bank account. Approving a payment twice, or a rejected one, is refused,
    so a double click can never add two periods."""
    p = db.get(PaymentRequest, payment_id)
    if not p:
        raise HTTPException(status_code=404, detail="Payment not found")
    if p.status != "pending":
        raise HTTPException(status_code=409, detail=f"This payment was already {p.status}.")
    plan = db.get(SubscriptionPlan, p.plan_id)
    sub = ps.activate(db, p.user_id, plan, p.billing_cycle, actor=admin, detail=f"Payment #{p.id} approved")
    p.status, p.reviewed_by, p.reviewed_at, p.subscription_id = "approved", admin.id, datetime.utcnow(), sub.id
    p.invoice_number = ps.next_invoice_number(db)
    ps.audit(db, admin, "payment.approve", "payment", p.id, f"{p.amount_cents / 100:.2f} {p.currency}, {plan.name}")
    ps.notify(
        db,
        p.user_id,
        "Payment approved",
        f"Your {plan.name} subscription is active. Invoice {p.invoice_number}.",
        "subscription",
    )
    db.commit()
    return _pay_row(db, p)


@router.post("/payments/{payment_id}/reject")
def reject(
    payment_id: int, body: ReasonIn, db: Session = Depends(get_db), admin: User = Depends(perm("payments.manage"))
):
    p = db.get(PaymentRequest, payment_id)
    if not p:
        raise HTTPException(status_code=404, detail="Payment not found")
    if p.status != "pending":
        raise HTTPException(status_code=409, detail=f"This payment was already {p.status}.")
    reason = ps.clean_text(body.reason, 500)
    if len(reason) < 3:
        raise HTTPException(status_code=400, detail="Tell the customer why it was rejected.")
    p.status, p.reviewed_by, p.reviewed_at, p.reject_reason = "rejected", admin.id, datetime.utcnow(), reason
    ps.audit(db, admin, "payment.reject", "payment", p.id, reason)
    ps.notify(
        db,
        p.user_id,
        "Payment not verified",
        f"We could not verify your receipt: {reason}. You can upload a new one.",
        "subscription",
    )
    db.commit()
    return _pay_row(db, p)


@router.get("/settings/bank")
def get_bank(db: Session = Depends(get_db), admin: User = Depends(perm("payments.read"))):
    return ps.get_setting(db, "bank_details", ps.DEFAULT_BANK)


@router.put("/settings/bank")
def put_bank(body: dict, db: Session = Depends(get_db), admin: User = Depends(perm("payments.manage"))):
    current = ps.get_setting(db, "bank_details", ps.DEFAULT_BANK)
    clean = {k: (ps.clean_text(str(body[k]), 400) if k in body else current[k]) for k in ps.DEFAULT_BANK}
    ps.set_setting(db, "bank_details", clean)
    ps.audit(db, admin, "settings.bank", "settings", "bank_details", "Payment account details changed")
    db.commit()
    return clean


# ------------------------------------------------------------------ support tickets (staff)
def _staff_ticket(db: Session, t: SupportTicket) -> dict:
    u, a = db.get(User, t.user_id), (db.get(User, t.assigned_to) if t.assigned_to else None)
    return {
        **_ticket_card(t),
        "assigned_to": t.assigned_to,
        "assignee_name": a.name if a else None,
        "user": {"id": u.id, "name": u.name, "email": u.email} if u else None,
    }


@router.get("/tickets")
def staff_tickets(
    q: str = "",
    status: Optional[str] = None,
    priority: Optional[str] = None,
    category: Optional[str] = None,
    assigned: Optional[str] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    staff_user: User = Depends(perm("support.read")),
):
    query = db.query(SupportTicket)
    for col, val in (
        (SupportTicket.status, status),
        (SupportTicket.priority, priority),
        (SupportTicket.category, category),
    ):
        if val:
            query = query.filter(col == val)
    if assigned == "me":
        query = query.filter(SupportTicket.assigned_to == staff_user.id)
    elif assigned == "unassigned":
        query = query.filter(SupportTicket.assigned_to.is_(None))
    if q.strip():
        query = query.filter(SupportTicket.subject.ilike(f"%{q.strip()}%"))
    total, rows = page_of(query.order_by(SupportTicket.updated_at.desc()), max(page, 1), page_size)
    return {"total": total, "page": page, "page_size": page_size, "items": [_staff_ticket(db, t) for t in rows]}


@router.get("/tickets/{ticket_id}")
def staff_ticket(ticket_id: int, db: Session = Depends(get_db), staff_user: User = Depends(perm("support.read"))):
    t = db.get(SupportTicket, ticket_id)
    if not t:
        raise HTTPException(status_code=404, detail="Ticket not found")
    msgs = db.query(TicketMessage).filter(TicketMessage.ticket_id == t.id).order_by(TicketMessage.id).all()
    return {**_staff_ticket(db, t), "messages": [message_out(m, staff_view=True) for m in msgs]}


@router.post("/tickets/{ticket_id}/messages", status_code=201)
async def staff_reply(
    ticket_id: int,
    body: str = Form(..., max_length=4000),
    internal: bool = Form(False),
    attachment: Optional[UploadFile] = File(None),
    db: Session = Depends(get_db),
    staff_user: User = Depends(perm("support.reply")),
):
    """A public reply (the customer sees it and is notified) or an internal note (staff only, never sent to the customer)."""
    t = db.get(SupportTicket, ticket_id)
    if not t:
        raise HTTPException(status_code=404, detail="Ticket not found")
    body = ps.clean_text(body)
    if not body:
        raise HTTPException(status_code=400, detail="Write a message first.")
    stored = orig = None
    if attachment is not None and attachment.filename:
        stored, _d, orig = await ps.save_image(attachment, "tickets")
    m = TicketMessage(
        ticket_id=t.id,
        author_id=staff_user.id,
        author_role="staff",
        body=body,
        is_internal=internal,
        attachment_file=stored,
        attachment_name=orig,
    )
    db.add(m)
    if not internal:
        t.status = "waiting_user" if t.status in ("open", "in_progress", "waiting_support") else t.status
        t.assigned_to = t.assigned_to or staff_user.id
        t.updated_at = datetime.utcnow()
        ps.notify(db, t.user_id, "Support replied", f"There is a new reply on your ticket: {t.subject}", "support")
    db.commit()
    return message_out(m, staff_view=True)


class TicketPatch(BaseModel):
    status: Optional[str] = None
    priority: Optional[str] = None
    assigned_to: Optional[int] = None
    unassign: bool = False


@router.patch("/tickets/{ticket_id}")
def patch_ticket(
    ticket_id: int, body: TicketPatch, db: Session = Depends(get_db), staff_user: User = Depends(perm("support.assign"))
):
    t = db.get(SupportTicket, ticket_id)
    if not t:
        raise HTTPException(status_code=404, detail="Ticket not found")
    if body.status is not None:
        if body.status not in TICKET_STATUSES:
            raise HTTPException(status_code=400, detail="Unknown status.")
        if body.status != t.status:
            t.status = body.status
            if body.status in ("resolved", "closed"):
                ps.notify(
                    db,
                    t.user_id,
                    "Ticket " + body.status,
                    f"Your ticket '{t.subject}' is {body.status}. You can rate our support.",
                    "support",
                )
    if body.priority is not None:
        if body.priority not in TICKET_PRIORITIES + ("urgent",):
            raise HTTPException(status_code=400, detail="Unknown priority.")
        t.priority = body.priority
    if body.unassign:
        t.assigned_to = None
    elif body.assigned_to is not None:
        target = db.get(User, body.assigned_to)
        if not target or ps.role_of(target) not in ps.TICKET_ROLES:
            raise HTTPException(status_code=400, detail="Tickets can only be assigned to staff.")
        t.assigned_to = target.id
    t.updated_at = datetime.utcnow()
    db.commit()
    return _staff_ticket(db, t)


# ------------------------------------------------------------------ documentation CMS
class CategoryIn(BaseModel):
    name: str = Field(..., max_length=80)
    sort_order: int = 0


class ArticleIn(BaseModel):
    category_id: int
    title: str = Field(..., max_length=160)
    slug: Optional[str] = None
    summary: str = Field("", max_length=300)
    body_md: str = Field("", max_length=60000)
    tags: str = Field("", max_length=200)
    status: str = Field("draft", pattern="^(draft|published|archived)$")
    sort_order: int = 0


@router.get("/docs")
def cms_docs(db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    cats = db.query(DocCategory).order_by(DocCategory.sort_order, DocCategory.id).all()
    arts = db.query(DocArticle).order_by(DocArticle.sort_order, DocArticle.id).all()
    return {
        "categories": [{"id": c.id, "name": c.name, "slug": c.slug, "sort_order": c.sort_order} for c in cats],
        "articles": [
            {
                "id": a.id,
                "category_id": a.category_id,
                "slug": a.slug,
                "title": a.title,
                "summary": a.summary,
                "status": a.status,
                "tags": a.tags,
                "sort_order": a.sort_order,
                "helpful_yes": a.helpful_yes,
                "helpful_no": a.helpful_no,
                "updated_at": _iso(a.updated_at),
            }
            for a in arts
        ],
    }


@router.get("/docs/articles/{article_id}")
def cms_article(article_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    a = db.get(DocArticle, article_id)
    if not a:
        raise HTTPException(status_code=404, detail="Article not found")
    return {
        "id": a.id,
        "category_id": a.category_id,
        "slug": a.slug,
        "title": a.title,
        "summary": a.summary,
        "body_md": a.body_md,
        "tags": a.tags,
        "status": a.status,
        "sort_order": a.sort_order,
    }


@router.post("/docs/categories", status_code=201)
def create_category(body: CategoryIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    slug = _slug(body.name)
    if db.query(DocCategory).filter(DocCategory.slug == slug).first():
        raise HTTPException(status_code=409, detail="This category already exists.")
    c = DocCategory(slug=slug, name=ps.clean_text(body.name, 80), sort_order=body.sort_order)
    db.add(c)
    ps.audit(db, admin, "docs.category.create", "category", slug)
    db.commit()
    return {"id": c.id, "slug": c.slug, "name": c.name, "sort_order": c.sort_order}


def _fill_article(a: DocArticle, body: ArticleIn, db: Session) -> None:
    if not db.get(DocCategory, body.category_id):
        raise HTTPException(status_code=400, detail="Choose a category.")
    slug = _slug(body.slug or body.title)
    clash = db.query(DocArticle).filter(DocArticle.slug == slug, DocArticle.id != (a.id or 0)).first()
    if clash:
        raise HTTPException(status_code=409, detail="Another article already uses this address.")
    a.category_id, a.slug, a.title = body.category_id, slug, ps.clean_text(body.title, 160)
    a.summary, a.tags, a.status, a.sort_order = (
        ps.clean_text(body.summary, 300),
        ps.clean_text(body.tags, 200),
        body.status,
        body.sort_order,
    )
    a.body_md = re.sub(
        r"<[^>]*>", "", body.body_md
    )  # Markdown only: raw HTML is stripped, so a page can never run a script
    a.updated_at = datetime.utcnow()


@router.post("/docs/articles", status_code=201)
def create_article(body: ArticleIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    a = DocArticle()
    _fill_article(a, body, db)
    db.add(a)
    db.flush()
    ps.audit(db, admin, "docs.article.create", "article", a.id, a.title)
    db.commit()
    return {"id": a.id, "slug": a.slug}


@router.put("/docs/articles/{article_id}")
def update_article(
    article_id: int, body: ArticleIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))
):
    a = db.get(DocArticle, article_id)
    if not a:
        raise HTTPException(status_code=404, detail="Article not found")
    _fill_article(a, body, db)
    ps.audit(db, admin, "docs.article.update", "article", a.id, f"{a.title} ({a.status})")
    db.commit()
    return {"id": a.id, "slug": a.slug}


class FaqIn(BaseModel):
    question: str = Field(..., max_length=300)
    answer: str = Field(..., max_length=4000)
    sort_order: int = 0
    is_published: bool = True


@router.get("/faqs")
def cms_faqs(db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    return [
        {
            "id": f.id,
            "question": f.question,
            "answer": f.answer,
            "sort_order": f.sort_order,
            "is_published": f.is_published,
        }
        for f in db.query(Faq).order_by(Faq.sort_order, Faq.id).all()
    ]


@router.post("/faqs", status_code=201)
def create_faq(body: FaqIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    f = Faq(
        question=ps.clean_text(body.question, 300),
        answer=ps.clean_text(body.answer),
        sort_order=body.sort_order,
        is_published=body.is_published,
    )
    db.add(f)
    ps.audit(db, admin, "docs.faq.create", "faq", "", f.question)
    db.commit()
    return {"id": f.id}


@router.put("/faqs/{faq_id}")
def update_faq(faq_id: int, body: FaqIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    f = db.get(Faq, faq_id)
    if not f:
        raise HTTPException(status_code=404, detail="FAQ not found")
    f.question, f.answer = ps.clean_text(body.question, 300), ps.clean_text(body.answer)
    f.sort_order, f.is_published = body.sort_order, body.is_published
    ps.audit(db, admin, "docs.faq.update", "faq", f.id, f.question)
    db.commit()
    return {"id": f.id}


@router.delete("/faqs/{faq_id}")
def delete_faq(faq_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    f = db.get(Faq, faq_id)
    if f:
        ps.audit(db, admin, "docs.faq.delete", "faq", f.id, f.question)
        db.delete(f)
        db.commit()
    return {"ok": True}


# ------------------------------------------------------------------ announcements
class AnnouncementIn(BaseModel):
    title: str = Field(..., max_length=160)
    body: str = Field("", max_length=4000)
    kind: str = Field("news", pattern="^(maintenance|feature|release|downtime|security|billing|news)$")
    audience: str = Field("all", pattern="^(all|subscribers)$")
    priority: str = Field("normal", pattern="^(normal|high)$")
    starts_at: Optional[datetime] = None
    ends_at: Optional[datetime] = None
    is_published: bool = False


def _ann(a: Announcement) -> dict:
    return {
        "id": a.id,
        "title": a.title,
        "body": a.body,
        "kind": a.kind,
        "audience": a.audience,
        "priority": a.priority,
        "starts_at": _iso(a.starts_at),
        "ends_at": _iso(a.ends_at),
        "is_published": a.is_published,
        "created_at": _iso(a.created_at),
    }


@router.get("/announcements")
def list_announcements(db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    return [_ann(a) for a in db.query(Announcement).order_by(Announcement.id.desc()).limit(100).all()]


def _fill_ann(a: Announcement, body: AnnouncementIn) -> None:
    a.title, a.body = ps.clean_text(body.title, 160), ps.clean_text(body.body)
    a.kind, a.audience, a.priority = body.kind, body.audience, body.priority
    a.starts_at = body.starts_at.replace(tzinfo=None) if body.starts_at else None
    a.ends_at = body.ends_at.replace(tzinfo=None) if body.ends_at else None


def _push(db: Session, a: Announcement) -> None:
    """Tells each user once, when the announcement is first published."""
    users = db.query(User).filter(User.status != "suspended").all()
    if a.audience == "subscribers":
        live = {s.user_id for s in db.query(Subscription).filter(Subscription.status.in_(ps.LIVE_STATUSES)).all()}
        users = [u for u in users if u.id in live]
    for u in users:
        ps.notify(db, u.id, a.title, a.body[:200], "announcement")


@router.post("/announcements", status_code=201)
def create_announcement(
    body: AnnouncementIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))
):
    a = Announcement()
    _fill_ann(a, body)
    a.is_published = body.is_published
    db.add(a)
    db.flush()
    if a.is_published:
        _push(db, a)
    ps.audit(db, admin, "announcement.create", "announcement", a.id, a.title)
    db.commit()
    return _ann(a)


@router.put("/announcements/{ann_id}")
def update_announcement(
    ann_id: int, body: AnnouncementIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))
):
    a = db.get(Announcement, ann_id)
    if not a:
        raise HTTPException(status_code=404, detail="Announcement not found")
    first_publish = body.is_published and not a.is_published
    _fill_ann(a, body)
    a.is_published = body.is_published
    if first_publish:
        _push(db, a)
    ps.audit(db, admin, "announcement.update", "announcement", a.id, f"{a.title} published={a.is_published}")
    db.commit()
    return _ann(a)


@router.delete("/announcements/{ann_id}")
def delete_announcement(ann_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    a = db.get(Announcement, ann_id)
    if a:
        ps.audit(db, admin, "announcement.delete", "announcement", a.id, a.title)
        db.delete(a)
        db.commit()
    return {"ok": True}


# ------------------------------------------------------------------ system and audit
@router.get("/system")
def system(db: Session = Depends(get_db), admin: User = Depends(perm("system.monitor"))):
    try:
        db.execute(text("select 1"))
        database = "ok"
    except Exception:
        database = "unavailable"
    since = datetime.utcnow() - timedelta(minutes=5)
    devices = db.query(Device).filter(Device.revoked_at.is_(None)).all()
    return {
        "api": "ok",
        "database": database,
        "version": "1.0.0",
        "checked_at": _iso(datetime.utcnow()),
        "devices": {
            "registered": len(devices),
            "seen_last_5_min": sum(1 for d in devices if d.last_seen and d.last_seen >= since),
        },
        "pending_payments": db.query(PaymentRequest).filter(PaymentRequest.status == "pending").count(),
        "tickets_awaiting_response": db.query(SupportTicket)
        .filter(SupportTicket.status.in_(("open", "waiting_support")))
        .count(),
        "note": "WebSocket and background job status are not reported by the server yet.",
    }


@router.get("/audit")
def audit_log(
    action: str = "",
    page: int = 1,
    page_size: int = Query(30, le=100),
    db: Session = Depends(get_db),
    admin: User = Depends(perm("audit.read")),
):
    q = db.query(PortalAuditLog)
    if action.strip():
        q = q.filter(PortalAuditLog.action.ilike(f"%{action.strip()}%"))
    total, rows = page_of(q.order_by(PortalAuditLog.id.desc()), max(page, 1), page_size)
    return {
        "total": total,
        "page": page,
        "page_size": page_size,
        "items": [
            {
                "id": r.id,
                "actor": r.actor_email,
                "action": r.action,
                "target": f"{r.target_type}:{r.target_id}",
                "detail": r.detail,
                "at": _iso(r.created_at),
            }
            for r in rows
        ],
    }


# ------------------------------------------------------------------ feedback from the apps
@router.get("/feedback")
def feedback(
    kind: Optional[str] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    staff_user: User = Depends(perm("support.read")),
):
    """Bug reports, star ratings and messages sent from the mobile / desktop apps and the web portal."""
    q = db.query(UserFeedback)
    if kind:
        q = q.filter(UserFeedback.kind == kind)
    rated = db.query(UserFeedback.rating).filter(UserFeedback.rating.isnot(None)).all()
    ratings = [r[0] for r in rated]
    total, rows = page_of(q.order_by(UserFeedback.id.desc()), max(page, 1), page_size)
    return {
        "total": total,
        "page": page,
        "page_size": page_size,
        "average_rating": round(sum(ratings) / len(ratings), 2) if ratings else None,
        "rating_count": len(ratings),
        "items": [
            {
                "id": r.id,
                "ref": r.ref,
                "email": r.email,
                "kind": r.kind,
                "message": r.message,
                "rating": r.rating,
                "has_screenshot": bool(r.screenshot),
                "at": _iso(r.created_at),
            }
            for r in rows
        ],
    }


@router.get("/feedback/{feedback_id}/screenshot")
def feedback_screenshot(
    feedback_id: int, db: Session = Depends(get_db), staff_user: User = Depends(perm("support.read"))
):
    from app.api import support

    r = db.get(UserFeedback, feedback_id)
    if not r or not r.screenshot or r.screenshot != __import__("os").path.basename(r.screenshot):
        raise HTTPException(status_code=404, detail="Not found")
    path = support.SUPPORT_DIR / r.screenshot
    if not path.is_file():
        raise HTTPException(status_code=404, detail="Not found")
    return FileResponse(path)
