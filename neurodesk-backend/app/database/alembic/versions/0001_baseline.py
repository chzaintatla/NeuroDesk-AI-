"""Baseline: the schema as it was when versioned migrations were introduced (2026-10-11).

Tables existing before this point were created by Base.metadata.create_all() and the additive column list in
app/database/migrate.py, so this revision changes nothing; it only marks the starting point.

Revision ID: 0001
"""
revision = "0001"
down_revision = None
branch_labels = None
depends_on = None


def upgrade() -> None:
    pass


def downgrade() -> None:
    pass
