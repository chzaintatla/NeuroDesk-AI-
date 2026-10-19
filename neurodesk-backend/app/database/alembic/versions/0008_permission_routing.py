"""Context-aware permission routing: where a task started, where its approval is shown and what must authorise
it, the exact action that was approved, one final decision per request, and an audit trail.

Each step checks first, because a brand-new database already gets all of this from create_all().

Revision ID: 0008
"""
import sqlalchemy as sa
from alembic import op

revision = "0008"
down_revision = "0007"
branch_labels = None
depends_on = None

_COLUMNS = [
    ("task_id", sa.Integer()), ("conversation_id", sa.Integer()), ("initiating_device_id", sa.Integer()),
    ("initiating_platform", sa.String()), ("initiating_surface", sa.String()), ("initiating_route", sa.String()),
    ("execution_device_id", sa.Integer()), ("execution_requirement", sa.String()), ("preferred_ui_route", sa.String()),
    ("fallback_ui_route", sa.String()), ("requested_action", sa.String()), ("request_summary", sa.Text()),
    ("request_details", sa.Text()), ("responded_by_device_id", sa.Integer()), ("approved_action_hash", sa.String(64)),
    ("task_version", sa.Integer()), ("routing_status", sa.String()),
]
_INDEXES = [
    ("ix_permission_requests_task_id", ["task_id"]),
    ("ix_permission_requests_conversation_id", ["conversation_id"]),
    ("ix_permreq_user_status", ["user_id", "status"]),
    ("ix_permreq_device_status", ["initiating_device_id", "status"]),
    ("ix_permreq_task_status", ["task_id", "status"]),
]


def _inspector():
    return sa.inspect(op.get_bind())


def upgrade() -> None:
    have_cols = {c["name"] for c in _inspector().get_columns("permission_requests")}
    for name, kind in _COLUMNS:
        if name not in have_cols:
            op.add_column("permission_requests", sa.Column(name, kind, nullable=True))
    # requests made before this change: they belong to the command they were asked for
    op.execute("UPDATE permission_requests SET task_id = command_id WHERE task_id IS NULL")
    op.execute("UPDATE permission_requests SET task_version = 1 WHERE task_version IS NULL")
    op.execute("UPDATE permission_requests SET routing_status = 'unrouted' WHERE routing_status IS NULL")

    have_idx = {i["name"] for i in _inspector().get_indexes("permission_requests")}
    for name, cols in _INDEXES:
        if name not in have_idx:
            op.create_index(name, "permission_requests", cols)

    tables = set(_inspector().get_table_names())
    if "permission_decisions" not in tables:
        op.create_table(
            "permission_decisions",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("permission_request_id", sa.Integer, sa.ForeignKey("permission_requests.id"), nullable=False),
            sa.Column("user_id", sa.Integer, sa.ForeignKey("users.id")),
            sa.Column("device_id", sa.Integer), sa.Column("decision", sa.String()),
            sa.Column("approved_action_hash", sa.String(64)), sa.Column("task_version", sa.Integer),
            sa.Column("created_at", sa.DateTime),
            sa.UniqueConstraint("permission_request_id", name="uq_permission_decisions_request"),
        )
        op.create_index("ix_permission_decisions_id", "permission_decisions", ["id"])
        op.create_index("ix_permission_decisions_user_id", "permission_decisions", ["user_id"])
    if "permission_audit_events" not in tables:
        op.create_table(
            "permission_audit_events",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("permission_request_id", sa.Integer, sa.ForeignKey("permission_requests.id")),
            sa.Column("user_id", sa.Integer), sa.Column("task_id", sa.Integer), sa.Column("event_type", sa.String()),
            sa.Column("from_status", sa.String()), sa.Column("to_status", sa.String()), sa.Column("device_id", sa.Integer),
            sa.Column("detail", sa.Text), sa.Column("created_at", sa.DateTime),
        )
        op.create_index("ix_permission_audit_events_id", "permission_audit_events", ["id"])
        op.create_index("ix_permission_audit_events_permission_request_id", "permission_audit_events", ["permission_request_id"])


def downgrade() -> None:
    op.drop_table("permission_audit_events")
    op.drop_table("permission_decisions")
    for name, _ in _INDEXES:
        op.drop_index(name, "permission_requests")
    with op.batch_alter_table("permission_requests") as batch:
        for name, _ in _COLUMNS:
            batch.drop_column(name)
