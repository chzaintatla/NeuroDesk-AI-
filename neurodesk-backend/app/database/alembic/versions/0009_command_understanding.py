"""Command understanding: capability documents, learned command examples, interpretations and clarification
states. Each table is created only when missing, because a brand-new database already gets them from create_all().

Revision ID: 0009
"""
import sqlalchemy as sa
from alembic import op

revision = "0009"
down_revision = "0008"
branch_labels = None
depends_on = None


def _tables():
    return set(sa.inspect(op.get_bind()).get_table_names())


def upgrade() -> None:
    tables = _tables()
    if "capability_documents" not in tables:
        op.create_table(
            "capability_documents",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("capability_id", sa.String), sa.Column("title", sa.String), sa.Column("content", sa.Text),
            sa.Column("meta", sa.Text), sa.Column("version", sa.String(16)), sa.Column("is_active", sa.Boolean),
            sa.Column("updated_at", sa.DateTime),
        )
        op.create_index("ix_capability_documents_id", "capability_documents", ["id"])
        op.create_index("ix_capability_documents_capability_id", "capability_documents", ["capability_id"], unique=True)
    if "command_examples" not in tables:
        op.create_table(
            "command_examples",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("example_text", sa.Text), sa.Column("intent", sa.String), sa.Column("normalized_intent", sa.String),
            sa.Column("expected_outcome", sa.String), sa.Column("meta", sa.Text), sa.Column("is_verified", sa.Boolean),
            sa.Column("created_at", sa.DateTime),
        )
        op.create_index("ix_command_examples_id", "command_examples", ["id"])
        op.create_index("ix_command_examples_intent", "command_examples", ["intent"])
    if "command_interpretations" not in tables:
        op.create_table(
            "command_interpretations",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")), sa.Column("conversation_id", sa.Integer),
            sa.Column("message_id", sa.Integer), sa.Column("command_id", sa.Integer),
            sa.Column("original_message", sa.Text), sa.Column("normalized_message", sa.Text),
            sa.Column("intent", sa.String), sa.Column("structured_result", sa.Text), sa.Column("feasibility", sa.String),
            sa.Column("retrieval_metadata", sa.Text), sa.Column("outcome", sa.String), sa.Column("latency_ms", sa.Integer),
            sa.Column("created_at", sa.DateTime),
        )
        for col in ("id", "user_id", "conversation_id", "command_id", "intent", "created_at"):
            op.create_index(f"ix_command_interpretations_{col}", "command_interpretations", [col])
    if "clarification_states" not in tables:
        op.create_table(
            "clarification_states",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")), sa.Column("conversation_id", sa.Integer),
            sa.Column("task_id", sa.Integer), sa.Column("pending_question", sa.Text), sa.Column("missing_fields", sa.Text),
            sa.Column("partial_intent", sa.Text), sa.Column("status", sa.String), sa.Column("expires_at", sa.DateTime),
            sa.Column("created_at", sa.DateTime),
        )
        for col in ("id", "user_id", "conversation_id"):
            op.create_index(f"ix_clarification_states_{col}", "clarification_states", [col])


def downgrade() -> None:
    for table in ("clarification_states", "command_interpretations", "command_examples", "capability_documents"):
        op.drop_table(table)
