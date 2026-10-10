"""Email: Google-connected Gmail accounts (encrypted OAuth tokens), Gmail accounts open in browser profiles
(reported by the NeuroDesk extension), the account chosen in each chat, and reply-sending policies.

Revision ID: 0003
"""
import sqlalchemy as sa
from alembic import op

revision = "0003"
down_revision = "0002"
branch_labels = None
depends_on = None


def _has_column(table: str, column: str) -> bool:
    return column in {c["name"] for c in sa.inspect(op.get_bind()).get_columns(table)}


def upgrade() -> None:
    tables = set(sa.inspect(op.get_bind()).get_table_names())
    if "email_accounts" not in tables:
        op.create_table(
            "email_accounts",
            sa.Column("id", sa.Integer, primary_key=True, index=True),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id"), index=True),
            sa.Column("provider", sa.String),
            sa.Column("email", sa.String),
            sa.Column("refresh_token_enc", sa.Text),
            sa.Column("access_token_enc", sa.Text, nullable=True),
            sa.Column("access_expires_at", sa.DateTime, nullable=True),
            sa.Column("scopes", sa.Text, nullable=True),
            sa.Column("connected_at", sa.DateTime),
        )
    if "browser_email_sessions" not in tables:
        op.create_table(
            "browser_email_sessions",
            sa.Column("id", sa.Integer, primary_key=True, index=True),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id"), index=True),
            sa.Column("device_id", sa.Integer, sa.ForeignKey("devices.id"), index=True),
            sa.Column("install_id", sa.String(64)),
            sa.Column("browser", sa.String),
            sa.Column("profile_label", sa.String),
            sa.Column("account_index", sa.Integer),
            sa.Column("email", sa.String, nullable=True),
            sa.Column("verified", sa.Integer),
            sa.Column("status", sa.String),
            sa.Column("last_error", sa.Text, nullable=True),
            sa.Column("last_seen_at", sa.DateTime),
        )
    if "email_send_policies" not in tables:
        op.create_table(
            "email_send_policies",
            sa.Column("id", sa.Integer, primary_key=True, index=True),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id"), index=True),
            sa.Column("account_id", sa.Integer, sa.ForeignKey("email_accounts.id"), nullable=True, index=True),
            sa.Column("browser_session_id", sa.Integer, nullable=True, index=True),
            sa.Column("mode", sa.String),
            sa.Column("allowed_recipients", sa.Text),
            sa.Column("max_per_day", sa.Integer),
            sa.Column("expires_at", sa.DateTime, nullable=True),
            sa.Column("created_at", sa.DateTime),
        )
    if not _has_column("conversations", "email_session_id"):
        op.add_column("conversations", sa.Column("email_session_id", sa.Integer, nullable=True))


def downgrade() -> None:
    op.drop_column("conversations", "email_session_id")
    op.drop_table("email_send_policies")
    op.drop_table("browser_email_sessions")
    op.drop_table("email_accounts")
