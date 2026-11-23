"""Email summaries: digest schedules and execution history.

Revision ID: 0012
Only adds two tables (checkfirst): existing data is left as it is.
"""
from alembic import op

revision = "0012"
down_revision = "0011"
branch_labels = None
depends_on = None

_TABLES = ("email_digest_schedules", "email_digest_executions")


def upgrade() -> None:
    from app.database.db import Base
    from app.database import models  # noqa: F401
    Base.metadata.create_all(bind=op.get_bind(), tables=[Base.metadata.tables[n] for n in _TABLES], checkfirst=True)


def downgrade() -> None:
    for t in reversed(_TABLES):
        op.drop_table(t)
