"""The browser profile each conversation automates (a reference to its NeuroDesk extension; no cookies or tokens).

Revision ID: 0005
"""
import sqlalchemy as sa
from alembic import op

revision = "0005"
down_revision = "0004"
branch_labels = None
depends_on = None


def upgrade() -> None:
    cols = {c["name"] for c in sa.inspect(op.get_bind()).get_columns("conversations")}
    if "browser_install_id" not in cols:
        op.add_column("conversations", sa.Column("browser_install_id", sa.String(64), nullable=True))
    if "browser_device_id" not in cols:
        op.add_column("conversations", sa.Column("browser_device_id", sa.Integer, nullable=True))
    if "browser_label" not in cols:
        op.add_column("conversations", sa.Column("browser_label", sa.String, nullable=True))


def downgrade() -> None:
    op.drop_column("conversations", "browser_label")
    op.drop_column("conversations", "browser_device_id")
    op.drop_column("conversations", "browser_install_id")
