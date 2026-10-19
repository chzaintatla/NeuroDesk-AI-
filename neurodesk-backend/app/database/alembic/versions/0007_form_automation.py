"""Form automation: sessions, fields, attachments and one-time approvals.

Revision ID: 0007
"""
import sqlalchemy as sa
from alembic import op

revision = "0007"
down_revision = "0006"
branch_labels = None
depends_on = None


def upgrade() -> None:
    have = set(sa.inspect(op.get_bind()).get_table_names())
    if "form_sessions" not in have:
        op.create_table(
            "form_sessions",
            sa.Column("id", sa.Integer, primary_key=True), sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")),
            sa.Column("conversation_id", sa.Integer), sa.Column("device_id", sa.Integer), sa.Column("task_id", sa.Integer),
            sa.Column("browser_install_id", sa.String(64)), sa.Column("form_url", sa.Text), sa.Column("final_url", sa.Text),
            sa.Column("form_title", sa.String), sa.Column("domain", sa.String), sa.Column("workflow_status", sa.String),
            sa.Column("status_reason", sa.Text), sa.Column("schema_version", sa.Integer), sa.Column("draft_version", sa.Integer),
            sa.Column("approved_draft_hash", sa.String(64)), sa.Column("approval_timestamp", sa.DateTime),
            sa.Column("submitted_timestamp", sa.DateTime), sa.Column("confirmation_reference", sa.String),
            sa.Column("instructions", sa.Text), sa.Column("risk_json", sa.Text), sa.Column("page_json", sa.Text),
            sa.Column("created_at", sa.DateTime), sa.Column("updated_at", sa.DateTime))
        op.create_index("ix_form_sessions_user_id", "form_sessions", ["user_id"])
        op.create_index("ix_form_sessions_conversation_id", "form_sessions", ["conversation_id"])
        op.create_index("ix_form_sessions_workflow_status", "form_sessions", ["workflow_status"])
    if "form_fields" not in have:
        op.create_table(
            "form_fields",
            sa.Column("id", sa.Integer, primary_key=True), sa.Column("session_id", sa.Integer, sa.ForeignKey("form_sessions.id")),
            sa.Column("stable_key", sa.String), sa.Column("label", sa.Text), sa.Column("field_type", sa.String), sa.Column("required", sa.Boolean),
            sa.Column("proposed_value_json", sa.Text), sa.Column("actual_value_json", sa.Text), sa.Column("value_source", sa.String),
            sa.Column("confidence", sa.String), sa.Column("validation_status", sa.String), sa.Column("user_reviewed", sa.Boolean),
            sa.Column("changed_since_approval", sa.Boolean), sa.Column("field_metadata_json", sa.Text), sa.Column("position", sa.Integer))
        op.create_index("ix_form_fields_session_id", "form_fields", ["session_id"])
    if "form_attachments" not in have:
        op.create_table(
            "form_attachments",
            sa.Column("id", sa.Integer, primary_key=True), sa.Column("session_id", sa.Integer, sa.ForeignKey("form_sessions.id")),
            sa.Column("field_key", sa.String), sa.Column("source", sa.String), sa.Column("pc_path", sa.Text), sa.Column("attachment_id", sa.String(64)),
            sa.Column("original_filename", sa.String), sa.Column("file_size", sa.Integer), sa.Column("detected_mime_type", sa.String),
            sa.Column("upload_status", sa.String), sa.Column("error", sa.Text), sa.Column("created_at", sa.DateTime))
        op.create_index("ix_form_attachments_session_id", "form_attachments", ["session_id"])
    if "form_approvals" not in have:
        op.create_table(
            "form_approvals",
            sa.Column("id", sa.Integer, primary_key=True), sa.Column("session_id", sa.Integer, sa.ForeignKey("form_sessions.id")),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")), sa.Column("draft_version", sa.Integer),
            sa.Column("approved_draft_hash", sa.String(64)), sa.Column("approval_status", sa.String), sa.Column("final_confirmation", sa.Boolean),
            sa.Column("approved_at", sa.DateTime), sa.Column("expires_at", sa.DateTime), sa.Column("invalidated_at", sa.DateTime),
            sa.Column("invalidated_reason", sa.String))
        op.create_index("ix_form_approvals_session_id", "form_approvals", ["session_id"])


def downgrade() -> None:
    for t in ("form_approvals", "form_attachments", "form_fields", "form_sessions"):
        op.drop_table(t)
