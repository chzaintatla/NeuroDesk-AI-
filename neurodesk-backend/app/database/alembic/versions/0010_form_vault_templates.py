"""Form automation: saved details for future forms, and form templates.

Revision ID: 0010
"""
import sqlalchemy as sa
from alembic import op

revision = "0010"
down_revision = "0009"
branch_labels = None
depends_on = None


def upgrade() -> None:
    have = set(sa.inspect(op.get_bind()).get_table_names())
    if "form_profile_items" not in have:
        op.create_table(
            "form_profile_items",
            sa.Column("id", sa.Integer, primary_key=True), sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")),
            sa.Column("item_key", sa.String), sa.Column("label", sa.String), sa.Column("value", sa.Text), sa.Column("source", sa.String),
            sa.Column("sensitive", sa.Boolean), sa.Column("allow_auto_use", sa.Boolean), sa.Column("created_at", sa.DateTime),
            sa.Column("updated_at", sa.DateTime))
        op.create_index("ix_form_profile_items_user_id", "form_profile_items", ["user_id"])
    if "form_templates" not in have:
        op.create_table(
            "form_templates",
            sa.Column("id", sa.Integer, primary_key=True), sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")),
            sa.Column("name", sa.String), sa.Column("domain", sa.String), sa.Column("mappings_json", sa.Text), sa.Column("created_at", sa.DateTime))
        op.create_index("ix_form_templates_user_id", "form_templates", ["user_id"])
        op.create_index("ix_form_templates_domain", "form_templates", ["domain"])


def downgrade() -> None:
    op.drop_table("form_templates")
    op.drop_table("form_profile_items")
