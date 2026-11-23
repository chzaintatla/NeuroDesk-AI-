"""Web portal: user role/status columns and the subscription, payment, support, documentation and audit tables.

Revision ID: 0011
Only adds: existing data is left as it is.
"""
import sqlalchemy as sa
from alembic import op

revision = "0011"
down_revision = "0010"
branch_labels = None
depends_on = None

_PORTAL_TABLES = (
    "subscription_plans", "subscriptions", "subscription_events", "payment_requests", "support_tickets", "ticket_messages",
    "doc_categories", "doc_articles", "faqs", "announcements", "portal_audit_logs", "portal_settings",
)


def upgrade() -> None:
    bind = op.get_bind()
    cols = {c["name"] for c in sa.inspect(bind).get_columns("users")}
    if "role" not in cols:
        op.add_column("users", sa.Column("role", sa.String, nullable=True, server_default="user"))
    if "status" not in cols:
        op.add_column("users", sa.Column("status", sa.String, nullable=True, server_default="active"))
    from app.database.db import Base
    from app.database import models  # noqa: F401  (loads every table, the portal ones included)
    Base.metadata.create_all(bind=bind, tables=[Base.metadata.tables[n] for n in _PORTAL_TABLES], checkfirst=True)


def downgrade() -> None:
    for t in reversed(_PORTAL_TABLES):
        op.drop_table(t)
    op.drop_column("users", "status")
    op.drop_column("users", "role")
