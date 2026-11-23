"""Unified email composer: drafts and send records.

Revision ID: 0014
Additive only: two new tables; nothing existing is changed or deleted (Outlook-era data in other tables is untouched).
"""
from alembic import op

revision = "0014"
down_revision = "0013"
branch_labels = None
depends_on = None


def upgrade() -> None:
    bind = op.get_bind()
    from app.database.db import Base
    from app.database import models  # noqa: F401
    Base.metadata.create_all(bind=bind, tables=[Base.metadata.tables["email_drafts"], Base.metadata.tables["email_send_records"]], checkfirst=True)


def downgrade() -> None:
    op.drop_table("email_send_records")
    op.drop_table("email_drafts")
