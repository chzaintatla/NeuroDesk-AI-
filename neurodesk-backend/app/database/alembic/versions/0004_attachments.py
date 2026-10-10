"""Attachments kept in the database (they used to be remembered only in memory, so a restart lost them).

Revision ID: 0004
"""
import sqlalchemy as sa
from alembic import op

revision = "0004"
down_revision = "0003"
branch_labels = None
depends_on = None


def upgrade() -> None:
    if "attachments" not in set(sa.inspect(op.get_bind()).get_table_names()):
        op.create_table(
            "attachments",
            sa.Column("id", sa.String(64), primary_key=True),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id"), index=True),
            sa.Column("conversation_id", sa.Integer, nullable=True, index=True),
            sa.Column("command_id", sa.Integer, nullable=True, index=True),
            sa.Column("name", sa.String),
            sa.Column("size", sa.Integer),
            sa.Column("sha256", sa.String(64)),
            sa.Column("stored_name", sa.String),
            sa.Column("created_at", sa.DateTime),
        )


def downgrade() -> None:
    op.drop_table("attachments")
