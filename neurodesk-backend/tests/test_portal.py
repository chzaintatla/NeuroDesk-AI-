"""Web portal: plans, bank-transfer payments verified by an admin, subscription lifecycle, support tickets, docs CMS, roles."""

import uuid

import pytest

from app.core.security import create_access_token, hash_password
from app.database.models import User

SAME = "same" + uuid.uuid4().hex
PNG = b"\x89PNG\r\n\x1a\n" + b"1" * 200


def png(tag: str = "a") -> bytes:
    return PNG + tag.encode()


def make_user(db, role="user"):
    u = User(
        name=f"{role} person",
        email=f"{role}_{uuid.uuid4().hex[:8]}@example.com",
        password=hash_password("Password@123"),
        is_verified=1,
        role=role,
        status="active",
    )
    db.add(u)
    db.commit()
    db.refresh(u)
    return u, {"Authorization": f"Bearer {create_access_token({'sub': u.email})}"}


@pytest.fixture()
def admin(db):
    return make_user(db, "admin")


@pytest.fixture()
def agent(db):
    return make_user(db, "support")


@pytest.fixture()
def customer(db):
    return make_user(db, "user")


def plans(client):
    return {p["slug"]: p for p in client.get("/portal/plans").json()}


def pay(client, headers, plan_id, tag=None, cycle="monthly"):
    tag = tag or uuid.uuid4().hex
    return client.post(
        "/portal/subscription/payments",
        data={"plan_id": plan_id, "billing_cycle": cycle, "transaction_ref": "TX1"},
        files={"receipt": (("r.png", png(tag), "image/png"))},
        headers=headers,
    )


# ---------------------------------------------------------------- plans
def test_plans_are_10_15_20_monthly_only_and_public(client):
    p = plans(client)
    assert [p[s]["price_monthly_cents"] for s in ("pro", "plus", "business")] == [1000, 1500, 2000]
    assert "starter" not in p and all(x["price_yearly_cents"] is None for x in p.values())


def test_plan_management_needs_admin(client, customer, agent, admin):
    body = {"name": "Team", "price_monthly_cents": 3000, "max_devices": 5, "features": ["x"]}
    assert client.post("/portal/admin/plans", json=body, headers=customer[1]).status_code == 403
    assert client.post("/portal/admin/plans", json=body, headers=agent[1]).status_code == 403
    assert client.post("/portal/admin/plans", json=body, headers=admin[1]).status_code == 201
    assert client.post("/portal/admin/plans", json=body, headers=admin[1]).status_code == 409  # same name


def test_hidden_plan_is_not_listed(client, admin):
    r = client.post(
        "/portal/admin/plans", json={"name": "Hidden", "price_monthly_cents": 100, "is_active": False}, headers=admin[1]
    )
    assert "hidden" not in plans(client)
    assert r.json()["is_active"] is False


# ---------------------------------------------------------------- payments and subscription
def test_payment_waits_for_admin_and_then_activates(client, customer, admin):
    plan = plans(client)["pro"]
    r = pay(client, customer[1], plan["id"])
    assert r.status_code == 201 and r.json()["status"] == "pending" and r.json()["amount_cents"] == 1000
    assert (
        client.get("/portal/subscription", headers=customer[1]).json()["subscription"] is None
    )  # a receipt alone activates nothing
    pid = r.json()["id"]
    assert (
        client.post(f"/portal/admin/payments/{pid}/approve", headers=customer[1]).status_code == 403
    )  # customers cannot approve
    ok = client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1])
    assert ok.status_code == 200 and ok.json()["invoice_number"].startswith("ND-")
    sub = client.get("/portal/subscription", headers=customer[1]).json()
    assert sub["subscription"]["status"] == "active" and sub["subscription"]["plan_name"] == "Pro"
    assert sub["entitlements"]["max_devices"] == 3
    assert any(n["title"] == "Payment approved" for n in client.get("/notifications/", headers=customer[1]).json())


def test_double_approval_adds_one_period(client, customer, admin):
    pid = pay(client, customer[1], plans(client)["plus"]["id"]).json()["id"]
    assert client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1]).status_code == 200
    assert client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1]).status_code == 409
    assert (
        client.post(f"/portal/admin/payments/{pid}/reject", json={"reason": "late"}, headers=admin[1]).status_code
        == 409
    )


def test_same_receipt_cannot_be_used_twice_but_a_rejected_one_can_be_replaced(client, customer, admin):
    plan = plans(client)["plus"]["id"]
    first = pay(client, customer[1], plan, tag=SAME)
    assert first.status_code == 201
    assert pay(client, customer[1], plan, tag=SAME).status_code == 409
    rej = client.post(
        f"/portal/admin/payments/{first.json()['id']}/reject",
        json={"reason": "Amount does not match"},
        headers=admin[1],
    )
    assert rej.json()["status"] == "rejected"
    assert (
        client.get("/portal/payments", headers=customer[1]).json()["items"][0]["reject_reason"]
        == "Amount does not match"
    )
    assert pay(client, customer[1], plan, tag="new").status_code == 201


def test_receipt_must_be_a_real_picture(client, customer):
    plan = plans(client)["plus"]["id"]
    r = client.post(
        "/portal/subscription/payments",
        data={"plan_id": plan},
        files={"receipt": ("r.png", b"<script>alert(1)</script>", "image/png")},
        headers=customer[1],
    )
    assert r.status_code == 415


def test_amount_comes_from_the_server(client, customer):
    plan = plans(client)["business"]
    r = client.post(
        "/portal/subscription/payments",
        data={"plan_id": plan["id"], "amount_cents": 1},
        files={"receipt": ("r.png", png("x"), "image/png")},
        headers=customer[1],
    )
    assert r.json()["amount_cents"] == 2000


def test_receipts_are_private(client, db, customer, admin):
    other = make_user(db)
    pid = pay(client, customer[1], plans(client)["plus"]["id"], tag="priv").json()["id"]
    assert client.get(f"/portal/payments/{pid}/receipt", headers=customer[1]).status_code == 200
    assert client.get(f"/portal/payments/{pid}/receipt", headers=other[1]).status_code == 404
    assert client.get(f"/portal/admin/payments/{pid}/receipt", headers=other[1]).status_code == 403
    assert client.get(f"/portal/admin/payments/{pid}/receipt", headers=admin[1]).status_code == 200
    assert client.get(f"/portal/payments/{pid}/invoice", headers=customer[1]).status_code == 409  # not approved yet


def test_plan_edit_does_not_change_existing_subscription_terms(client, customer, admin):
    plan = plans(client)["pro"]
    pid = pay(client, customer[1], plan["id"], tag="snap").json()["id"]
    client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1])
    edit = {"name": "Pro", "price_monthly_cents": 9900, "max_devices": 1, "features": []}
    r = client.put(f"/portal/admin/plans/{plan['id']}", json=edit, headers=admin[1])
    assert r.json()["version"] == 2
    sub = client.get("/portal/subscription", headers=customer[1]).json()
    assert sub["entitlements"]["max_devices"] == 3 and sub["subscription"]["terms"]["price_monthly_cents"] == 1000
    client.put(
        f"/portal/admin/plans/{plan['id']}",
        json={**edit, "price_monthly_cents": 1000, "max_devices": 3, "features": []},
        headers=admin[1],
    )


def test_cancel_resume_and_expiry(client, db, customer, admin):
    from datetime import datetime, timedelta
    from app.database.portal_models import Subscription

    pid = pay(client, customer[1], plans(client)["plus"]["id"], tag="life").json()["id"]
    client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1])
    assert client.post("/portal/subscription/cancel", headers=customer[1]).json()["cancel_at_period_end"] is True
    assert (
        client.get("/portal/subscription", headers=customer[1]).json()["subscription"]["status"] == "active"
    )  # paid period continues
    assert client.post("/portal/subscription/resume", headers=customer[1]).json()["cancel_at_period_end"] is False
    sub = db.query(Subscription).filter(Subscription.user_id == customer[0].id).first()
    sub.current_period_end = datetime.utcnow() - timedelta(days=1)
    db.commit()
    assert client.get("/portal/subscription", headers=customer[1]).json()["subscription"] is None  # expired on read
    assert client.get("/portal/subscription", headers=customer[1]).json()["entitlements"]["subscribed"] is False


def test_device_limit_follows_the_plan(client, customer, admin):
    one = client.post(
        "/portal/admin/plans", json={"name": "Solo", "price_monthly_cents": 700, "max_devices": 1}, headers=admin[1]
    ).json()
    pid = pay(client, customer[1], one["id"], tag="dev").json()["id"]
    client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1])
    body = {"device_name": "PC", "os": "Windows"}
    assert client.post("/devices/register", json=body, headers=customer[1]).status_code == 200
    assert client.post("/devices/register", json=body, headers=customer[1]).status_code == 403  # Solo: 1 device


def test_admin_grant_and_extend_need_a_reason(client, customer, admin):
    plan = plans(client)["pro"]["id"]
    bad = client.post(
        "/portal/admin/subscriptions/grant",
        json={"user_id": customer[0].id, "plan_id": plan, "reason": ""},
        headers=admin[1],
    )
    assert bad.status_code == 422
    ok = client.post(
        "/portal/admin/subscriptions/grant",
        json={"user_id": customer[0].id, "plan_id": plan, "days": 10, "reason": "Beta tester"},
        headers=admin[1],
    )
    assert ok.status_code == 201 and ok.json()["is_complimentary"] is True
    sid = ok.json()["id"]
    assert (
        client.post(
            f"/portal/admin/subscriptions/{sid}/extend", json={"days": 5, "reason": ""}, headers=admin[1]
        ).status_code
        == 422
    )
    assert (
        client.post(
            f"/portal/admin/subscriptions/{sid}/extend", json={"days": 5, "reason": "Outage"}, headers=admin[1]
        ).status_code
        == 200
    )
    log = client.get("/portal/admin/audit", headers=admin[1]).json()["items"]
    assert {"subscription.grant", "subscription.extend"} <= {r["action"] for r in log}


# ---------------------------------------------------------------- roles and users
def test_staff_areas_are_protected_on_the_server(client, customer, agent):
    for path in (
        "/portal/admin/stats",
        "/portal/admin/users",
        "/portal/admin/payments",
        "/portal/admin/audit",
        "/portal/admin/system",
    ):
        assert client.get(path, headers=customer[1]).status_code == 403
        assert client.get(path, headers=agent[1]).status_code == 403  # support agents have no admin access
    assert client.get("/portal/admin/tickets", headers=customer[1]).status_code == 403
    assert client.get("/portal/admin/tickets", headers=agent[1]).status_code == 200
    assert client.get("/portal/admin/stats").status_code == 401


def test_stats_use_real_data(client, customer, admin):
    pid = pay(client, customer[1], plans(client)["pro"]["id"], tag="st").json()["id"]
    client.post(f"/portal/admin/payments/{pid}/approve", headers=admin[1])
    s = client.get("/portal/admin/stats", headers=admin[1]).json()
    assert s["subscriptions"]["active"] >= 1 and s["revenue_cents"] >= 1000 and s["mrr_cents"] >= 1000
    assert len(s["charts"]["registrations"]) == 6


def test_suspended_user_is_locked_out_and_role_changes_are_super_only(client, db, customer, admin):
    r = client.post(f"/portal/admin/users/{customer[0].id}/suspend", json={"reason": "abuse"}, headers=admin[1])
    assert r.json()["status"] == "suspended"
    assert client.get("/portal/me", headers=customer[1]).status_code == 403
    login = client.post("/auth/login", data={"username": customer[0].email, "password": "Password@123"})
    assert login.status_code == 403
    assert client.post(f"/portal/admin/users/{customer[0].id}/reactivate", json={}, headers=admin[1]).status_code == 200
    assert client.get("/portal/me", headers=customer[1]).status_code == 200
    assert (
        client.put(f"/portal/admin/users/{customer[0].id}/role", json={"role": "admin"}, headers=admin[1]).status_code
        == 403
    )
    assert (
        client.post(f"/portal/admin/users/{admin[0].id}/suspend", json={}, headers=admin[1]).status_code == 400
    )  # not yourself


def test_role_sent_by_the_client_is_ignored(client, customer):
    h = {**customer[1], "X-Role": "superadmin"}
    assert client.get("/portal/admin/users?role=superadmin", headers=h).status_code == 403
    assert client.get("/portal/me", headers=h).json()["role"] == "user"


def test_admin_emails_bootstrap(client, db, monkeypatch):
    from app.core.config import settings

    u, h = make_user(db)
    monkeypatch.setattr(settings, "ADMIN_EMAILS", u.email)
    assert client.get("/portal/me", headers=h).json()["role"] == "superadmin"
    assert client.get("/portal/admin/stats", headers=h).status_code == 200


# ---------------------------------------------------------------- tickets
def ticket(client, headers, **extra):
    data = {"subject": "Cannot connect", "body": "My PC is offline", "category": "desktop_agent", **extra}
    return client.post(
        "/portal/tickets", data=data, files={"attachment": ("s.png", png("t"), "image/png")}, headers=headers
    )


def test_ticket_with_screenshot_and_ownership(client, db, customer, agent):
    t = ticket(client, customer[1])
    assert t.status_code == 201
    tid = t.json()["id"]
    other = make_user(db)
    assert client.get(f"/portal/tickets/{tid}", headers=other[1]).status_code == 404
    assert client.post(f"/portal/tickets/{tid}/messages", data={"body": "hi"}, headers=other[1]).status_code == 404
    assert client.get("/portal/tickets", headers=other[1]).json()["total"] == 0
    detail = client.get(f"/portal/tickets/{tid}", headers=customer[1]).json()
    mid = detail["messages"][0]["id"]
    assert detail["messages"][0]["has_attachment"] is True
    assert client.get(f"/portal/tickets/attachments/{mid}", headers=customer[1]).status_code == 200
    assert client.get(f"/portal/tickets/attachments/{mid}", headers=other[1]).status_code == 404
    assert client.get(f"/portal/tickets/attachments/{mid}", headers=agent[1]).status_code == 200


def test_ticket_validation(client, customer):
    assert ticket(client, customer[1], category="nonsense").status_code == 400
    bad = client.post(
        "/portal/tickets",
        data={"subject": "x", "body": "y"},
        files={"attachment": ("s.png", b"MZ not a picture", "image/png")},
        headers=customer[1],
    )
    assert bad.status_code == 415


def test_internal_notes_never_reach_the_customer(client, customer, agent):
    tid = ticket(client, customer[1]).json()["id"]
    assert (
        client.post(
            f"/portal/admin/tickets/{tid}/messages",
            data={"body": "customer seems confused", "internal": "true"},
            headers=agent[1],
        ).status_code
        == 201
    )
    assert (
        client.post(
            f"/portal/admin/tickets/{tid}/messages", data={"body": "Please restart the agent"}, headers=agent[1]
        ).status_code
        == 201
    )
    mine = client.get(f"/portal/tickets/{tid}", headers=customer[1]).json()
    assert [m["body"] for m in mine["messages"]] == ["My PC is offline", "Please restart the agent"]
    assert mine["status"] == "waiting_user"
    staff = client.get(f"/portal/admin/tickets/{tid}", headers=agent[1]).json()
    assert len(staff["messages"]) == 3 and staff["messages"][1]["is_internal"] is True
    internal_id = staff["messages"][1]["id"]
    assert client.get(f"/portal/tickets/attachments/{internal_id}", headers=customer[1]).status_code == 404


def test_ticket_lifecycle_reopen_and_rating(client, customer, agent):
    tid = ticket(client, customer[1]).json()["id"]
    assert (
        client.post(f"/portal/tickets/{tid}/rate", data={"rating": 5}, headers=customer[1]).status_code == 409
    )  # not resolved yet
    assert (
        client.patch(
            f"/portal/admin/tickets/{tid}", json={"status": "resolved", "priority": "high"}, headers=agent[1]
        ).json()["status"]
        == "resolved"
    )
    assert (
        client.post(f"/portal/tickets/{tid}/rate", data={"rating": 5, "comment": "Fast"}, headers=customer[1]).json()[
            "rating"
        ]
        == 5
    )
    assert client.post(f"/portal/tickets/{tid}/reopen", headers=customer[1]).json()["status"] == "open"
    assert client.post(f"/portal/tickets/{tid}/reopen", headers=customer[1]).status_code == 409
    assert client.patch(f"/portal/admin/tickets/{tid}", json={"status": "bogus"}, headers=agent[1]).status_code == 400
    assert (
        client.patch(f"/portal/admin/tickets/{tid}", json={"assigned_to": customer[0].id}, headers=agent[1]).status_code
        == 400
    )  # staff only
    assert (
        client.patch(f"/portal/admin/tickets/{tid}", json={"assigned_to": agent[0].id}, headers=agent[1]).json()[
            "assigned_to"
        ]
        == agent[0].id
    )


# ---------------------------------------------------------------- documentation
def test_docs_seeded_search_and_cms(client, admin, customer):
    cats = client.get("/portal/docs").json()
    assert any(a["slug"] == "how-to-subscribe" for c in cats for a in c["articles"])
    assert client.get("/portal/docs/search?q=24 to 48").json()
    cat = client.post("/portal/admin/docs/categories", json={"name": "Extras"}, headers=admin[1])
    assert cat.status_code == 201
    body = {
        "category_id": cat.json()["id"],
        "title": "Draft page",
        "body_md": "Hello <script>alert(1)</script> world",
        "status": "draft",
    }
    assert client.post("/portal/admin/docs/articles", json=body, headers=customer[1]).status_code == 403
    art = client.post("/portal/admin/docs/articles", json=body, headers=admin[1])
    assert art.status_code == 201
    assert client.get("/portal/docs/draft-page").status_code == 404  # drafts are not public
    client.put(
        f"/portal/admin/docs/articles/{art.json()['id']}", json={**body, "status": "published"}, headers=admin[1]
    )
    page = client.get("/portal/docs/draft-page").json()
    assert "<script>" not in page["body_md"]
    assert client.post("/portal/docs/draft-page/feedback", data={"helpful": "true"}).status_code == 200
    client.put(f"/portal/admin/docs/articles/{art.json()['id']}", json={**body, "status": "archived"}, headers=admin[1])
    assert client.get("/portal/docs/draft-page").status_code == 404


def test_announcements_publish_and_notify(client, admin, customer):
    a = client.post(
        "/portal/admin/announcements",
        json={"title": "Maintenance tonight", "body": "Short downtime", "kind": "maintenance", "is_published": True},
        headers=admin[1],
    )
    assert a.status_code == 201
    assert any(x["title"] == "Maintenance tonight" for x in client.get("/portal/announcements").json())
    assert any(n["title"] == "Maintenance tonight" for n in client.get("/notifications/", headers=customer[1]).json())


def test_bank_details_are_admin_only_to_change_but_users_can_read(client, admin, customer):
    assert client.put("/portal/admin/settings/bank", json={"bank_name": "X"}, headers=customer[1]).status_code == 403
    client.put(
        "/portal/admin/settings/bank", json={"bank_name": "Demo Bank", "account_number": "000111"}, headers=admin[1]
    )
    info = client.get("/portal/payment-info", headers=customer[1]).json()
    assert info["bank_name"] == "Demo Bank" and "24" in info["verification_hours"]


def test_change_password(client, customer):
    h = customer[1]
    assert (
        client.post(
            "/portal/change-password", data={"current_password": "wrong", "new_password": "Newpass@123"}, headers=h
        ).status_code
        == 400
    )
    assert (
        client.post(
            "/portal/change-password", data={"current_password": "Password@123", "new_password": "short"}, headers=h
        ).status_code
        == 400
    )
    assert (
        client.post(
            "/portal/change-password",
            data={"current_password": "Password@123", "new_password": "Newpass@123"},
            headers=h,
        ).status_code
        == 200
    )
    assert (
        client.post("/auth/login", data={"username": customer[0].email, "password": "Newpass@123"}).status_code == 200
    )


def test_first_web_sign_in_claims_super_admin_once(client, db):
    from app.database.portal_models import PortalSetting
    from app.database.models import User as U

    saved = [(u.id, u.role) for u in db.query(U).filter(U.role.in_(("admin", "superadmin"))).all()]
    for uid, _ in saved:
        db.get(U, uid).role = "user"
    row = db.get(PortalSetting, "admin_claimed")
    if row:
        db.delete(row)
    db.commit()
    try:
        first, h1 = make_user(db)
        second, h2 = make_user(db)
        assert client.get("/portal/me", headers=h1).json()["admin_unclaimed"] is True
        assert client.post("/portal/claim-admin", headers=h1).json()["role"] == "superadmin"
        assert client.get("/portal/admin/stats", headers=h1).status_code == 200
        assert client.post("/portal/claim-admin", headers=h2).status_code == 409  # only the first
        assert client.get("/portal/admin/stats", headers=h2).status_code == 403
        assert client.get("/portal/me", headers=h2).json()["admin_unclaimed"] is False
    finally:
        db.expire_all()
        db.get(U, first.id).role = "user"
        for uid, role in saved:
            db.get(U, uid).role = role
        db.commit()


def test_app_feedback_with_rating_reaches_the_admin_portal(client, admin, customer, tmp_path, monkeypatch):
    from app.api import support

    monkeypatch.setattr(support, "SUPPORT_DIR", tmp_path)
    assert (
        client.post(
            "/support/messages",
            data={"kind": "feedback", "message": "Love the remote view", "rating": "5"},
            headers=customer[1],
        ).status_code
        == 201
    )
    r = client.post(
        "/support/messages",
        data={"kind": "bug", "message": "QR freezes"},
        files={"screenshot": ("s.png", png("fb"), "image/png")},
        headers=customer[1],
    )
    assert r.status_code == 201
    out = client.get("/portal/admin/feedback", headers=admin[1]).json()
    assert out["average_rating"] is not None and out["rating_count"] >= 1
    bug = next(i for i in out["items"] if i["kind"] == "bug" and i["message"] == "QR freezes")
    assert client.get(f"/portal/admin/feedback/{bug['id']}/screenshot", headers=admin[1]).status_code == 200
    assert client.get("/portal/admin/feedback", headers=customer[1]).status_code == 403
