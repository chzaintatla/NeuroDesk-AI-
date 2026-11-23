"""Customer side of the web portal (the mobile app can call the same endpoints): plans, subscription, bank-transfer payments
with a receipt picture, support tickets with pictures, documentation, FAQ, announcements.

Every query is filtered by the signed-in user's id, so changing an id in a URL never shows another customer's data."""

import json
from datetime import datetime, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse
from sqlalchemy import or_
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.core.security import hash_password, verify_password
from app.database.models import Device, User
from app.database.portal_models import (
    Announcement,
    DocArticle,
    DocCategory,
    Faq,
    PaymentRequest,
    Subscription,
    SubscriptionEvent,
    SubscriptionPlan,
    SupportTicket,
    TicketMessage,
)
from app.services import portal_service as ps

router = APIRouter(prefix="/portal", tags=["Portal"])

TICKET_CATEGORIES = (
    "account",
    "login",
    "subscription",
    "payment",
    "installation",
    "desktop_agent",
    "ai_commands",
    "file_manager",
    "browser_automation",
    "technical",
    "other",
)
TICKET_PRIORITIES = ("low", "normal", "high")
TICKET_STATUSES = ("open", "in_progress", "waiting_user", "waiting_support", "resolved", "closed")


def page_of(query, page: int, size: int):
    total = query.count()
    return total, query.offset((page - 1) * size).limit(size).all()


def _iso(d):
    return d.isoformat() + "Z" if d else None


# ------------------------------------------------------------------ public: plans, docs, faq, announcements
@router.get("/plans")
def plans(db: Session = Depends(get_db)):
    rows = (
        db.query(SubscriptionPlan)
        .filter(SubscriptionPlan.is_active.is_(True), SubscriptionPlan.is_archived.is_(False))
        .order_by(SubscriptionPlan.sort_order, SubscriptionPlan.id)
        .all()
    )
    return [ps.plan_out(p) for p in rows]


def _article_card(a: DocArticle) -> dict:
    return {
        "id": a.id,
        "slug": a.slug,
        "title": a.title,
        "summary": a.summary,
        "category_id": a.category_id,
        "tags": a.tags,
        "updated_at": _iso(a.updated_at),
    }


@router.get("/docs")
def docs(db: Session = Depends(get_db)):
    cats = db.query(DocCategory).order_by(DocCategory.sort_order, DocCategory.id).all()
    arts = (
        db.query(DocArticle)
        .filter(DocArticle.status == "published")
        .order_by(DocArticle.sort_order, DocArticle.id)
        .all()
    )
    return [
        {
            "id": c.id,
            "slug": c.slug,
            "name": c.name,
            "articles": [_article_card(a) for a in arts if a.category_id == c.id],
        }
        for c in cats
    ]


@router.get("/docs/search")
def docs_search(q: str = Query("", max_length=100), db: Session = Depends(get_db)):
    q = q.strip()
    if len(q) < 2:
        return []
    like = f"%{q}%"
    rows = (
        db.query(DocArticle)
        .filter(
            DocArticle.status == "published",
            or_(
                DocArticle.title.ilike(like),
                DocArticle.summary.ilike(like),
                DocArticle.body_md.ilike(like),
                DocArticle.tags.ilike(like),
            ),
        )
        .order_by(DocArticle.sort_order)
        .limit(20)
        .all()
    )
    return [_article_card(a) for a in rows]


@router.get("/docs/{slug}")
def doc(slug: str, db: Session = Depends(get_db)):
    a = db.query(DocArticle).filter(DocArticle.slug == slug, DocArticle.status == "published").first()
    if not a:
        raise HTTPException(status_code=404, detail="Article not found")
    return {**_article_card(a), "body_md": a.body_md, "helpful_yes": a.helpful_yes, "helpful_no": a.helpful_no}


@router.post("/docs/{slug}/feedback")
def doc_feedback(slug: str, helpful: bool = Form(...), db: Session = Depends(get_db)):
    a = db.query(DocArticle).filter(DocArticle.slug == slug, DocArticle.status == "published").first()
    if not a:
        raise HTTPException(status_code=404, detail="Article not found")
    if helpful:
        a.helpful_yes = (a.helpful_yes or 0) + 1
    else:
        a.helpful_no = (a.helpful_no or 0) + 1
    db.commit()
    return {"ok": True}


@router.get("/faqs")
def faqs(db: Session = Depends(get_db)):
    rows = db.query(Faq).filter(Faq.is_published.is_(True)).order_by(Faq.sort_order, Faq.id).all()
    return [{"id": f.id, "question": f.question, "answer": f.answer} for f in rows]


@router.get("/announcements")
def announcements(db: Session = Depends(get_db)):
    now = datetime.utcnow()
    rows = (
        db.query(Announcement)
        .filter(
            Announcement.is_published.is_(True),
            Announcement.audience == "all",
            or_(Announcement.starts_at.is_(None), Announcement.starts_at <= now),
            or_(Announcement.ends_at.is_(None), Announcement.ends_at >= now),
        )
        .order_by(Announcement.id.desc())
        .limit(10)
        .all()
    )
    return [
        {
            "id": a.id,
            "title": a.title,
            "body": a.body,
            "kind": a.kind,
            "priority": a.priority,
            "created_at": _iso(a.created_at),
        }
        for a in rows
    ]


# ------------------------------------------------------------------ account
@router.get("/me")
def me(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    return {
        "id": user.id,
        "name": user.name,
        "email": user.email,
        "role": ps.role_of(user),
        "status": user.status or "active",
        "created_at": _iso(user.created_at),
        "avatar_url": user.avatar_url,
        "entitlements": ps.entitlements(db, user),
        "admin_unclaimed": ps.admin_unclaimed(db),
        "permissions": sorted(ps.perms_of(user)),
    }


@router.post("/claim-admin")
def claim_admin(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    """The first verified account that signs in to the web portal while no administrator exists becomes the super
    administrator. It works once: after that this endpoint refuses everyone. Sign in yourself right after installing."""
    if not user.is_verified or not ps.admin_unclaimed(db):
        raise HTTPException(status_code=409, detail="An administrator already exists.")
    user.role = "superadmin"
    ps.set_setting(db, "admin_claimed", {"user_id": user.id})
    ps.audit(db, user, "admin.claimed", "user", user.id, "First sign-in became super administrator")
    db.commit()
    return {"role": "superadmin"}


@router.post("/change-password")
def change_password(
    current_password: str = Form(...),
    new_password: str = Form(...),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    ps.rate_limit(f"pw:{user.id}", 5, 3600)
    if not verify_password(current_password, user.password):
        raise HTTPException(status_code=400, detail="Your current password is not correct.")
    from app.api.auth import PASSWORD_REGEX
    import re

    if not re.match(PASSWORD_REGEX, new_password):
        raise HTTPException(
            status_code=400,
            detail="Use at least 8 characters with an uppercase letter, a lowercase letter, a digit and a special character (@$!%*?&).",
        )
    user.password = hash_password(new_password)
    ps.notify(
        db,
        user.id,
        "Password changed",
        "Your password was changed. If this was not you, contact support right away.",
        "security",
    )
    db.commit()
    return {"ok": True}


# ------------------------------------------------------------------ subscription and payments
@router.get("/payment-info")
def payment_info(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    return ps.get_setting(db, "bank_details", ps.DEFAULT_BANK)


@router.get("/subscription")
def my_subscription(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    sub = ps.current_subscription(db, user.id)
    plan = db.get(SubscriptionPlan, sub.plan_id) if sub else None
    events = (
        db.query(SubscriptionEvent)
        .filter(SubscriptionEvent.user_id == user.id)
        .order_by(SubscriptionEvent.id.desc())
        .limit(50)
        .all()
    )
    pending = (
        db.query(PaymentRequest).filter(PaymentRequest.user_id == user.id, PaymentRequest.status == "pending").count()
    )
    return {
        "subscription": ps.subscription_out(sub, plan) if sub else None,
        "entitlements": ps.entitlements(db, user),
        "pending_payments": pending,
        "history": [{"event": e.event, "detail": e.detail, "at": _iso(e.created_at)} for e in events],
    }


@router.post("/subscription/payments", status_code=201)
async def submit_payment(
    plan_id: int = Form(...),
    billing_cycle: str = Form("monthly"),
    transaction_ref: str = Form("", max_length=120),
    payer_name: str = Form("", max_length=120),
    receipt: UploadFile = File(...),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    """Buy, renew, upgrade or downgrade: pay the plan's price by bank transfer and send the receipt picture. The amount is
    taken from the plan on the server, never from the request. Nothing is activated until an admin approves the receipt."""
    ps.rate_limit(f"pay:{user.id}", 10, 3600)
    plan = db.get(SubscriptionPlan, plan_id)
    if not plan or not plan.is_active or plan.is_archived:
        raise HTTPException(status_code=404, detail="That plan is not available.")
    amount = ps.price_for(plan, billing_cycle)
    if amount <= 0:
        raise HTTPException(status_code=400, detail="This plan needs no payment.")
    if (
        db.query(PaymentRequest).filter(PaymentRequest.user_id == user.id, PaymentRequest.status == "pending").count()
        >= 3
    ):
        raise HTTPException(
            status_code=409,
            detail="You already have payments waiting for verification. Please wait for them to be reviewed.",
        )
    name, digest, _orig = await ps.save_image(receipt, "receipts")
    if (
        db.query(PaymentRequest)
        .filter(PaymentRequest.receipt_sha256 == digest, PaymentRequest.status != "rejected")
        .first()
    ):
        raise HTTPException(status_code=409, detail="This receipt picture was already submitted.")
    p = PaymentRequest(
        user_id=user.id,
        plan_id=plan.id,
        billing_cycle=billing_cycle,
        amount_cents=amount,
        currency=plan.currency,
        transaction_ref=ps.clean_text(transaction_ref, 120),
        payer_name=ps.clean_text(payer_name, 120),
        receipt_file=name,
        receipt_sha256=digest,
        plan_snapshot_json=json.dumps(ps.plan_terms(plan)),
    )
    db.add(p)
    ps.notify(
        db,
        user.id,
        "Payment received for review",
        f"We received your receipt for the {plan.name} plan. It is verified within 24 to 48 hours.",
        "subscription",
    )
    db.commit()
    db.refresh(p)
    return ps.payment_out(p, plan.name)


@router.get("/payments")
def my_payments(
    status: Optional[str] = None,
    plan_id: Optional[int] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    q = db.query(PaymentRequest).filter(PaymentRequest.user_id == user.id)
    if status:
        q = q.filter(PaymentRequest.status == status)
    if plan_id:
        q = q.filter(PaymentRequest.plan_id == plan_id)
    total, rows = page_of(q.order_by(PaymentRequest.id.desc()), max(page, 1), page_size)
    return {"total": total, "page": page, "page_size": page_size, "items": [ps.payment_out(p) for p in rows]}


def _own_payment(db: Session, payment_id: int, user: User) -> PaymentRequest:
    p = db.get(PaymentRequest, payment_id)
    if not p or p.user_id != user.id:
        raise HTTPException(status_code=404, detail="Payment not found")
    return p


@router.get("/payments/{payment_id}/receipt")
def my_receipt(payment_id: int, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    return FileResponse(ps.file_path("receipts", _own_payment(db, payment_id, user).receipt_file))


@router.get("/payments/{payment_id}/invoice")
def my_invoice(payment_id: int, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    p = _own_payment(db, payment_id, user)
    if p.status != "approved":
        raise HTTPException(status_code=409, detail="An invoice exists once the payment is approved.")
    t = json.loads(p.plan_snapshot_json or "{}")
    return {
        "invoice_number": p.invoice_number,
        "date": _iso(p.reviewed_at),
        "customer": {"name": user.name, "email": user.email},
        "plan": t.get("name"),
        "billing_cycle": p.billing_cycle,
        "amount_cents": p.amount_cents,
        "currency": p.currency,
        "payment_method": "Bank transfer",
        "transaction_ref": p.transaction_ref,
        "status": "paid",
    }


@router.post("/subscription/cancel")
def cancel(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    sub = ps.current_subscription(db, user.id)
    if not sub:
        raise HTTPException(status_code=404, detail="You have no active subscription.")
    sub.cancel_at_period_end = True
    ps.log_event(db, sub, "cancel_requested", "Stays active until the end of the paid period.", user)
    ps.notify(
        db,
        user.id,
        "Subscription cancelled",
        "Your plan stays active until the end of the period you paid for.",
        "subscription",
    )
    db.commit()
    return ps.subscription_out(sub, db.get(SubscriptionPlan, sub.plan_id))


@router.post("/subscription/resume")
def resume(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    sub = ps.current_subscription(db, user.id)
    if not sub or not sub.cancel_at_period_end:
        raise HTTPException(status_code=409, detail="There is no cancellation to undo.")
    sub.cancel_at_period_end = False
    ps.log_event(db, sub, "resumed", "", user)
    db.commit()
    return ps.subscription_out(sub, db.get(SubscriptionPlan, sub.plan_id))


@router.post("/subscription/trial")
def start_trial(plan_id: int = Form(...), db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    plan = db.get(SubscriptionPlan, plan_id)
    if not plan or not plan.is_active or plan.is_archived or not plan.trial_days:
        raise HTTPException(status_code=404, detail="This plan has no free trial.")
    if db.query(Subscription).filter(Subscription.user_id == user.id).count():
        raise HTTPException(status_code=409, detail="A free trial is only for accounts that never had a subscription.")
    sub = ps.activate(
        db,
        user.id,
        plan,
        "monthly",
        status="trialing",
        days=plan.trial_days,
        detail=f"{plan.trial_days}-day free trial",
    )
    ps.notify(
        db, user.id, "Free trial started", f"Your {plan.name} trial runs for {plan.trial_days} days.", "subscription"
    )
    db.commit()
    return ps.subscription_out(sub, plan)


# ------------------------------------------------------------------ devices summary (the device endpoints themselves are /devices)
@router.get("/dashboard")
def dashboard(db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    from app.services import presence_service

    devices = presence_service.refresh(
        db, db.query(Device).filter(Device.user_id == user.id, Device.revoked_at.is_(None)).all()
    )
    tickets = (
        db.query(SupportTicket)
        .filter(SupportTicket.user_id == user.id)
        .order_by(SupportTicket.updated_at.desc())
        .limit(5)
        .all()
    )
    from app.database.models import Command, Notification

    cmds = db.query(Command).filter(Command.user_id == user.id).order_by(Command.id.desc()).limit(5).all()
    unread = db.query(Notification).filter(Notification.user_id == user.id, Notification.is_read == 0).count()
    sub = ps.current_subscription(db, user.id)
    return {
        "subscription": ps.subscription_out(sub, db.get(SubscriptionPlan, sub.plan_id)) if sub else None,
        "devices": [
            {"id": d.id, "name": d.device_name, "os": d.os, "status": d.status, "last_seen": _iso(d.last_seen)}
            for d in devices
        ],
        "recent_commands": [
            {"id": c.id, "command": (c.command or "")[:120], "status": c.status, "created_at": _iso(c.created_at)}
            for c in cmds
        ],
        "recent_tickets": [_ticket_card(t) for t in tickets],
        "unread_notifications": unread,
    }


# ------------------------------------------------------------------ support tickets
def _ticket_card(t: SupportTicket) -> dict:
    return {
        "id": t.id,
        "subject": t.subject,
        "category": t.category,
        "priority": t.priority,
        "status": t.status,
        "rating": t.rating,
        "created_at": _iso(t.created_at),
        "updated_at": _iso(t.updated_at),
    }


def message_out(m: TicketMessage, staff_view: bool = False) -> dict:
    out = {
        "id": m.id,
        "author_role": m.author_role,
        "body": m.body,
        "created_at": _iso(m.created_at),
        "attachment_name": m.attachment_name,
        "has_attachment": bool(m.attachment_file),
    }
    if staff_view:
        out["is_internal"] = bool(m.is_internal)
        out["author_id"] = m.author_id
    return out


@router.post("/tickets", status_code=201)
async def create_ticket(
    subject: str = Form(..., max_length=160),
    body: str = Form(..., max_length=4000),
    category: str = Form("other"),
    priority: str = Form("normal"),
    attachment: Optional[UploadFile] = File(None),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    ps.rate_limit(f"ticket:{user.id}", 15, 3600)
    subject, body = ps.clean_text(subject, 160), ps.clean_text(body)
    if not subject or not body:
        raise HTTPException(status_code=400, detail="Write a subject and describe the problem.")
    if category not in TICKET_CATEGORIES or priority not in TICKET_PRIORITIES:
        raise HTTPException(status_code=400, detail="Unknown category or priority.")
    now = datetime.utcnow()
    t = SupportTicket(
        user_id=user.id,
        subject=subject,
        category=category,
        priority=priority,
        status="open",
        created_at=now,
        updated_at=now,
    )
    db.add(t)
    db.flush()
    stored = orig = None
    if attachment is not None and attachment.filename:
        stored, _digest, orig = await ps.save_image(attachment, "tickets")
    db.add(
        TicketMessage(
            ticket_id=t.id,
            author_id=user.id,
            author_role="user",
            body=body,
            attachment_file=stored,
            attachment_name=orig,
        )
    )
    db.commit()
    return _ticket_card(t)


@router.get("/tickets")
def my_tickets(
    status: Optional[str] = None,
    page: int = 1,
    page_size: int = Query(20, le=100),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    q = db.query(SupportTicket).filter(SupportTicket.user_id == user.id)
    if status:
        q = q.filter(SupportTicket.status == status)
    total, rows = page_of(q.order_by(SupportTicket.updated_at.desc()), max(page, 1), page_size)
    return {"total": total, "page": page, "page_size": page_size, "items": [_ticket_card(t) for t in rows]}


def _own_ticket(db: Session, ticket_id: int, user: User) -> SupportTicket:
    t = db.get(SupportTicket, ticket_id)
    if not t or t.user_id != user.id:
        raise HTTPException(status_code=404, detail="Ticket not found")
    return t


@router.get("/tickets/{ticket_id}")
def ticket_detail(ticket_id: int, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    t = _own_ticket(db, ticket_id, user)
    msgs = (
        db.query(TicketMessage)
        .filter(TicketMessage.ticket_id == t.id, TicketMessage.is_internal.is_(False))
        .order_by(TicketMessage.id)
        .all()
    )
    return {**_ticket_card(t), "rating_comment": t.rating_comment, "messages": [message_out(m) for m in msgs]}


@router.post("/tickets/{ticket_id}/messages", status_code=201)
async def ticket_reply(
    ticket_id: int,
    body: str = Form(..., max_length=4000),
    attachment: Optional[UploadFile] = File(None),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    ps.rate_limit(f"reply:{user.id}", 40, 3600)
    t = _own_ticket(db, ticket_id, user)
    if t.status == "closed":
        raise HTTPException(status_code=409, detail="This ticket is closed. Reopen it to reply.")
    body = ps.clean_text(body)
    if not body:
        raise HTTPException(status_code=400, detail="Write a message first.")
    stored = orig = None
    if attachment is not None and attachment.filename:
        stored, _digest, orig = await ps.save_image(attachment, "tickets")
    m = TicketMessage(
        ticket_id=t.id, author_id=user.id, author_role="user", body=body, attachment_file=stored, attachment_name=orig
    )
    db.add(m)
    t.status = "waiting_support" if t.status in ("waiting_user", "resolved", "waiting_support") else t.status
    t.updated_at = datetime.utcnow()
    db.commit()
    return message_out(m)


@router.post("/tickets/{ticket_id}/reopen")
def reopen(ticket_id: int, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    t = _own_ticket(db, ticket_id, user)
    if t.status not in ("resolved", "closed"):
        raise HTTPException(status_code=409, detail="Only a resolved or closed ticket can be reopened.")
    if t.updated_at and datetime.utcnow() - t.updated_at > timedelta(days=14):
        raise HTTPException(
            status_code=409, detail="This ticket was closed more than 14 days ago. Please open a new one."
        )
    t.status = "open"
    t.updated_at = datetime.utcnow()
    db.commit()
    return _ticket_card(t)


@router.post("/tickets/{ticket_id}/rate")
def rate(
    ticket_id: int,
    rating: int = Form(...),
    comment: str = Form("", max_length=1000),
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
):
    t = _own_ticket(db, ticket_id, user)
    if t.status not in ("resolved", "closed"):
        raise HTTPException(status_code=409, detail="You can rate support once the ticket is resolved.")
    if not 1 <= rating <= 5:
        raise HTTPException(status_code=400, detail="The rating is 1 to 5 stars.")
    t.rating, t.rating_comment = rating, ps.clean_text(comment, 1000)
    db.commit()
    return _ticket_card(t)


@router.get("/tickets/attachments/{message_id}")
def ticket_attachment(message_id: int, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    """The picture of one message: its ticket's owner, or support staff. Internal notes are never served to a customer."""
    m = db.get(TicketMessage, message_id)
    t = db.get(SupportTicket, m.ticket_id) if m else None
    if not m or not t:
        raise HTTPException(status_code=404, detail="Not found")
    staff = ps.has_perm(user, "support.read")
    if not staff and (t.user_id != user.id or m.is_internal):
        raise HTTPException(status_code=404, detail="Not found")
    return FileResponse(ps.file_path("tickets", m.attachment_file))


# ------------------------------------------------------------------ public: app ratings and feedback
@router.get("/reviews")
def reviews(limit: int = Query(12, ge=1, le=50), db: Session = Depends(get_db)):
    """What users said in the apps' rating pop-up and feedback form, for the public website: the average, how many
    people rated, the split by stars, and the latest written feedback. Only a first name is shown, never an e-mail."""
    from app.api.support import SUPPORT_DIR

    path = SUPPORT_DIR / "messages.jsonl"
    rows = []
    if path.exists():
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines()[-2000:]:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("kind") == "feedback" and isinstance(e.get("rating"), int) and 1 <= e["rating"] <= 5:
                rows.append(e)
    # one rating per person: their latest one counts
    latest = {}
    for e in rows:
        latest[e.get("user_id")] = e
    rows = list(latest.values())
    dist = {str(i): 0 for i in range(1, 6)}
    for e in rows:
        dist[str(e["rating"])] += 1
    count = len(rows)
    avg = round(sum(e["rating"] for e in rows) / count, 1) if count else 0
    written = [e for e in rows if len((e.get("message") or "").strip()) >= 3][::-1][:limit]
    names = (
        {u.id: u.name for u in db.query(User).filter(User.id.in_([e.get("user_id") for e in written])).all()}
        if written
        else {}
    )
    items = [
        {
            "name": (names.get(e.get("user_id")) or "A NeuroDesk user").split()[0],
            "rating": e["rating"],
            "message": e["message"].strip()[:400],
            "at": e.get("at"),
        }
        for e in written
    ]
    return {"average": avg, "count": count, "distribution": dist, "reviews": items}
