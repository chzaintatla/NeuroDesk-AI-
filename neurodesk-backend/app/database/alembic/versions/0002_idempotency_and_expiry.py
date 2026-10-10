"""messages.client_message_id (a resent message is recognised, not run twice) and
permission_requests.expires_at (an unanswered approval stops being valid).

Each step checks first, because a brand-new database already gets these columns from create_all().

Revision ID: 0002
"""
import sqlalchemy as sa
from alembic import op

revision = "0002"
down_revision = "0001"
branch_labels = None
depends_on = None


def _has_column(table: str, column: str) -> bool:
    return column in {c["name"] for c in sa.inspect(op.get_bind()).get_columns(table)}


def _has_index(table: str, name: str) -> bool:
    return name in {i["name"] for i in sa.inspect(op.get_bind()).get_indexes(table)}


def upgrade() -> None:
    if not _has_column("messages", "client_message_id"):
        op.add_column("messages", sa.Column("client_message_id", sa.String(64), nullable=True))
    if not _has_index("messages", "ix_messages_client_message_id"):
        op.create_index("ix_messages_client_message_id", "messages", ["client_message_id"])
    if not _has_column("permission_requests", "expires_at"):
        op.add_column("permission_requests", sa.Column("expires_at", sa.DateTime(), nullable=True))
    # history lists and searches sort by these
    if not _has_index("conversations", "ix_conversations_user_last_message"):
        op.create_index("ix_conversations_user_last_message", "conversations", ["user_id", "last_message_at"])
    if not _has_index("commands", "ix_commands_user_created"):
        op.create_index("ix_commands_user_created", "commands", ["user_id", "created_at"])


def downgrade() -> None:
    op.drop_index("ix_commands_user_created", "commands")
    op.drop_index("ix_conversations_user_last_message", "conversations")
    op.drop_column("permission_requests", "expires_at")
    op.drop_index("ix_messages_client_message_id", "messages")
    op.drop_column("messages", "client_message_id")
