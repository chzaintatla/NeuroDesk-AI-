"""Plans become $10 Pro / $15 Plus / $20 Business, monthly only; user feedback table.

Revision ID: 0013
Plans an admin already edited (version > 1) are left alone.
"""
import json
from datetime import datetime

import sqlalchemy as sa
from alembic import op

revision = "0013"
down_revision = "0012"
branch_labels = None
depends_on = None

PRO = ["Remote desktop: see and control your PC", "AI chat and commands", "Browser and e-mail automation", "Terminal commands with approval",
       "File manager and app control", "Task history and notifications", "Up to 3 connected PCs", "Standard support"]
PLUS = ["Everything in Pro", "Up to 5 connected PCs", "Higher AI and automation limits", "Form automation", "Standard support"]


def upgrade() -> None:
    bind = op.get_bind()
    from app.database.db import Base
    from app.database import models  # noqa: F401
    Base.metadata.create_all(bind=bind, tables=[Base.metadata.tables["user_feedback"]], checkfirst=True)
    plans = sa.table("subscription_plans", *[sa.column(c) for c in (
        "id", "slug", "name", "description", "price_monthly_cents", "price_yearly_cents", "currency", "trial_days", "features_json", "max_devices",
        "ai_requests_per_month", "automation_tasks_per_month", "storage_mb", "browser_automation", "support_level", "is_featured", "is_active",
        "is_archived", "sort_order", "version", "created_at", "updated_at")])
    rows = {r.slug: r for r in bind.execute(sa.select(plans.c.slug, plans.c.version, plans.c.price_monthly_cents)).fetchall()}
    if "starter" in rows and rows["starter"].version == 1:
        bind.execute(plans.update().where(plans.c.slug == "starter").values(is_archived=True, is_active=False))
    bind.execute(plans.update().where(plans.c.version == 1).values(price_yearly_cents=None))
    if "pro" in rows and rows["pro"].version == 1:
        bind.execute(plans.update().where(plans.c.slug == "pro").values(features_json=json.dumps(PRO), sort_order=1, is_featured=True))
    if "business" in rows and rows["business"].version == 1:
        bind.execute(plans.update().where(plans.c.slug == "business").values(sort_order=3))
    if rows and "plus" not in rows:  # an older database; a fresh one is seeded by app/services/portal_seed.py
        now = datetime.utcnow()
        bind.execute(plans.insert().values(slug="plus", name="Plus", description="More PCs and higher limits.", price_monthly_cents=1500,
                                           price_yearly_cents=None, currency="USD", trial_days=0, features_json=json.dumps(PLUS), max_devices=5,
                                           ai_requests_per_month=3000, automation_tasks_per_month=1000, storage_mb=5000, browser_automation=True,
                                           support_level="standard", is_featured=False, is_active=True, is_archived=False, sort_order=2, version=1,
                                           created_at=now, updated_at=now))


def downgrade() -> None:
    op.drop_table("user_feedback")
