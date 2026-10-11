"""Installed applications with their details (stable id, version, publisher, how to open), and the app-list state.

Revision ID: 0006
"""
import sqlalchemy as sa
from alembic import op

revision = "0006"
down_revision = "0005"
branch_labels = None
depends_on = None

_APPS = [("app_id", sa.String(32)), ("publisher", sa.String), ("version", sa.String), ("install_date", sa.String),
         ("install_location", sa.Text), ("app_type", sa.String), ("scope", sa.String), ("source", sa.String), ("category", sa.String),
         ("launchable", sa.Boolean), ("details", sa.Text), ("last_launched_at", sa.DateTime)]
_INV = [("apps_status", sa.String), ("apps_refreshed_at", sa.DateTime), ("apps_error", sa.Text), ("apps_command_id", sa.Integer),
        ("running_json", sa.Text), ("running_at", sa.DateTime)]


def upgrade() -> None:
    insp = sa.inspect(op.get_bind())
    for table, cols in (("installed_applications", _APPS), ("system_inventory", _INV)):
        have = {c["name"] for c in insp.get_columns(table)}
        for name, typ in cols:
            if name not in have:
                op.add_column(table, sa.Column(name, typ, nullable=True))
    if "ix_installed_applications_app_id" not in {i["name"] for i in insp.get_indexes("installed_applications")}:
        op.create_index("ix_installed_applications_app_id", "installed_applications", ["app_id"])


def downgrade() -> None:
    op.drop_index("ix_installed_applications_app_id", "installed_applications")
    for table, cols in (("installed_applications", _APPS), ("system_inventory", _INV)):
        for name, _ in cols:
            op.drop_column(table, name)
