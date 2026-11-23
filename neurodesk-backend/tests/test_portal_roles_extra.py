"""Granular admin permissions, the date-range analytics endpoint and admin-managed downloads."""

import pytest

from tests.test_portal import make_user, plans, pay  # noqa: F401  (fixtures come from the same helpers)

GOOD = {
    "platform": "windows",
    "title": "NeuroDesk Agent",
    "version": "1.0.0",
    "url": "https://example.com/agent.exe",
    "is_published": True,
}


@pytest.fixture()
def roles(db):
    return {r: make_user(db, r) for r in ("user", "support", "billing", "analyst", "admin", "superadmin")}


def code(client, method, path, who, **kw):
    return getattr(client, method)(path, headers=who[1], **kw).status_code


def test_role_permission_matrix(client, roles):
    expect = {  # role -> (path, allowed)
        "billing": {
            "/portal/admin/payments": 200,
            "/portal/admin/plans": 200,
            "/portal/admin/users": 403,
            "/portal/admin/tickets": 403,
            "/portal/admin/audit": 403,
            "/portal/admin/docs": 403,
            "/portal/admin/system": 403,
            "/portal/admin/analytics": 200,
        },
        "analyst": {
            "/portal/admin/analytics": 200,
            "/portal/admin/system": 200,
            "/portal/admin/payments": 403,
            "/portal/admin/users": 403,
            "/portal/admin/tickets": 403,
        },
        "support": {
            "/portal/admin/tickets": 200,
            "/portal/admin/analytics": 403,
            "/portal/admin/payments": 403,
            "/portal/admin/users": 403,
        },
        "admin": {
            "/portal/admin/users": 200,
            "/portal/admin/payments": 200,
            "/portal/admin/audit": 200,
            "/portal/admin/analytics": 200,
        },
        "user": {"/portal/admin/analytics": 403, "/portal/admin/tickets": 403, "/portal/admin/downloads": 403},
    }
    for role, paths in expect.items():
        for path, want in paths.items():
            assert code(client, "get", path, roles[role]) == want, (role, path)


def test_analyst_is_read_only_and_billing_cannot_manage_users(client, roles):
    assert code(client, "post", "/portal/admin/downloads", roles["analyst"], json=GOOD) == 403
    uid = roles["user"][0].id
    assert code(client, "post", f"/portal/admin/users/{uid}/suspend", roles["billing"], json={"reason": "x"}) == 403
    assert (
        code(client, "put", f"/portal/admin/users/{uid}/role", roles["admin"], json={"role": "support"}) == 403
    )  # super only


def test_me_lists_permissions_and_new_roles_can_be_assigned(client, roles):
    p = client.get("/portal/me", headers=roles["billing"][1]).json()
    assert "payments.manage" in p["permissions"] and "users.manage" not in p["permissions"]
    uid = roles["user"][0].id
    r = client.put(f"/portal/admin/users/{uid}/role", json={"role": "analyst"}, headers=roles["superadmin"][1])
    assert r.status_code == 200 and r.json()["role"] == "analyst"


def test_analytics_ranges_and_validation(client, roles):
    h = roles["admin"][1]
    for rng, n in (("today", 1), ("7d", 7), ("30d", 30), ("90d", 90)):
        d = client.get(f"/portal/admin/analytics?range={rng}", headers=h).json()
        assert len(d["series"]["registrations"]) == n
    d = client.get("/portal/admin/analytics?range=custom&start=2026-01-01&end=2026-01-10", headers=h).json()
    assert len(d["series"]["tasks"]) == 10 and d["totals"]["tasks"] == 0
    assert client.get("/portal/admin/analytics?range=custom&start=bad&end=x", headers=h).status_code == 400
    assert client.get("/portal/admin/analytics?range=1y", headers=h).status_code == 400
    assert client.get("/portal/admin/analytics?range=7d").status_code == 401


def test_analytics_counts_new_signups(client, db, roles):
    from datetime import datetime

    u, _ = roles["user"]
    u.created_at = datetime.utcnow()
    db.commit()
    d = client.get("/portal/admin/analytics?range=today", headers=roles["admin"][1]).json()
    assert d["totals"]["new_users"] >= 1 and d["series"]["registrations"][0]["value"] >= 1


def test_downloads_are_admin_managed_and_https_only(client, roles):
    assert client.get("/portal/downloads").json() == []
    assert (
        code(
            client, "post", "/portal/admin/downloads", roles["admin"], json={**GOOD, "url": "http://example.com/a.exe"}
        )
        == 400
    )
    assert (
        code(client, "post", "/portal/admin/downloads", roles["admin"], json={**GOOD, "url": "javascript:alert(1)"})
        == 400
    )
    assert code(client, "post", "/portal/admin/downloads", roles["admin"], json={**GOOD, "sha256": "zz"}) == 400
    assert (
        code(client, "post", "/portal/admin/downloads", roles["admin"], json={**GOOD, "platform": "playstation"}) == 400
    )
    r = client.post("/portal/admin/downloads", json=GOOD, headers=roles["admin"][1])
    assert r.status_code == 201
    did = r.json()["id"]
    pub = client.get("/portal/downloads").json()
    assert len(pub) == 1 and pub[0]["url"] == GOOD["url"] and "is_published" not in pub[0]
    client.put(f"/portal/admin/downloads/{did}", json={**GOOD, "is_published": False}, headers=roles["admin"][1])
    assert client.get("/portal/downloads").json() == []  # unpublished is hidden
    assert client.delete(f"/portal/admin/downloads/{did}", headers=roles["admin"][1]).status_code == 200
    audit = client.get("/portal/admin/audit?action=download", headers=roles["admin"][1]).json()
    assert audit["total"] == 3
