"""Admin-managed download links for the web portal Downloads page.

Revision ID: 0015
"""
from alembic import op

revision = "0015"
down_revision = "0014"
branch_labels = None
depends_on = None


def upgrade() -> None:
    from app.database.db import Base
    from app.database import models  # noqa: F401
    from app.database import portal_models  # noqa: F401
    Base.metadata.create_all(bind=op.get_bind(), tables=[Base.metadata.tables["app_downloads"]], checkfirst=True)


def downgrade() -> None:
    op.drop_table("app_downloads")
