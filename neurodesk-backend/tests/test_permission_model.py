"""Permission routing, phase 1: the data model and its migration.

New columns/tables/indexes exist on a fresh database; migration 0008 upgrades an older database without losing
requests (they are backfilled); and the database itself allows only one final decision per request."""

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import create_engine, inspect, text
from sqlalchemy.exc import IntegrityError

from app.database.db import engine
from app.database.migrations import _DIR
from app.database.models import Command, PermissionAuditEvent, PermissionDecision, PermissionRequest

NEW_COLUMNS = {
    "task_id",
    "conversation_id",
    "initiating_device_id",
    "initiating_platform",
    "initiating_surface",
    "initiating_route",
    "execution_device_id",
    "execution_requirement",
    "preferred_ui_route",
    "fallback_ui_route",
    "requested_action",
    "request_summary",
    "request_details",
    "responded_by_device_id",
    "approved_action_hash",
    "task_version",
    "routing_status",
}


def test_fresh_database_has_the_routing_model():
    insp = inspect(engine)
    assert NEW_COLUMNS <= {c["name"] for c in insp.get_columns("permission_requests")}
    assert {"permission_decisions", "permission_audit_events"} <= set(insp.get_table_names())
    indexes = {i["name"] for i in insp.get_indexes("permission_requests")}
    assert {"ix_permreq_user_status", "ix_permreq_device_status", "ix_permreq_task_status"} <= indexes


def test_new_request_defaults(db, user):
    cmd = Command(user_id=user.id, command="x", status="pending", execution_plan="{}")
    db.add(cmd)
    db.commit()
    req = PermissionRequest(user_id=user.id, command_id=cmd.id, category="files", risk_level="dangerous")
    db.add(req)
    db.commit()
    db.refresh(req)
    assert req.status == "pending" and req.task_version == 1 and req.routing_status == "unrouted"
    assert req.initiating_surface is None  # old callers need not know about routing


def _decision(request_id, user_id, decision):
    return PermissionDecision(permission_request_id=request_id, user_id=user_id, decision=decision)


def test_only_one_final_decision_per_request(db, user):
    cmd = Command(user_id=user.id, command="x", status="pending", execution_plan="{}")
    db.add(cmd)
    db.commit()
    req = PermissionRequest(user_id=user.id, command_id=cmd.id, category="files", risk_level="dangerous")
    db.add(req)
    db.commit()
    db.add(_decision(req.id, user.id, "allow_once"))
    db.commit()
    db.add(_decision(req.id, user.id, "deny"))  # a second, conflicting answer
    with pytest.raises(IntegrityError):
        db.commit()
    db.rollback()
    assert db.query(PermissionDecision).filter_by(permission_request_id=req.id).count() == 1


def test_audit_events_are_stored(db, user):
    cmd = Command(user_id=user.id, command="x", status="pending", execution_plan="{}")
    db.add(cmd)
    db.commit()
    req = PermissionRequest(user_id=user.id, command_id=cmd.id, category="files", risk_level="safe")
    db.add(req)
    db.commit()
    db.add(
        PermissionAuditEvent(permission_request_id=req.id, user_id=user.id, event_type="created", to_status="pending")
    )
    db.commit()
    assert db.query(PermissionAuditEvent).filter_by(permission_request_id=req.id).one().event_type == "created"


def test_migration_0008_upgrades_an_older_database(tmp_path):
    """An old database (permission_requests as it was at 0007) keeps its rows and gains the new fields."""
    url = f"sqlite:///{tmp_path / 'old.db'}"
    old = create_engine(url)
    with old.begin() as c:
        c.execute(text("CREATE TABLE users (id INTEGER PRIMARY KEY)"))
        c.execute(
            text(
                "CREATE TABLE permission_requests (id INTEGER PRIMARY KEY, user_id INTEGER REFERENCES users(id), command_id INTEGER, "
                "category VARCHAR, risk_level VARCHAR, reason TEXT, status VARCHAR, created_at DATETIME, resolved_at DATETIME, expires_at DATETIME)"
            )
        )
        c.execute(text("INSERT INTO users (id) VALUES (1)"))
        c.execute(
            text(
                "INSERT INTO permission_requests (id, user_id, command_id, category, risk_level, status) "
                "VALUES (7, 1, 42, 'files', 'dangerous', 'pending')"
            )
        )
        c.execute(text("CREATE TABLE alembic_version (version_num VARCHAR(32) NOT NULL PRIMARY KEY)"))
        c.execute(text("INSERT INTO alembic_version VALUES ('0007')"))

    cfg = Config()
    cfg.set_main_option("script_location", str(_DIR))
    with old.begin() as connection:
        cfg.attributes["connection"] = connection
        command.upgrade(cfg, "0008")

    insp = inspect(old)
    assert NEW_COLUMNS <= {c["name"] for c in insp.get_columns("permission_requests")}
    assert {"permission_decisions", "permission_audit_events"} <= set(insp.get_table_names())
    with old.connect() as c:
        row = c.execute(
            text("SELECT task_id, task_version, routing_status, status FROM permission_requests WHERE id = 7")
        ).one()
        assert tuple(row) == (42, 1, "unrouted", "pending")  # backfilled; the request itself is untouched

    with old.begin() as connection:  # and it can be undone
        cfg.attributes["connection"] = connection
        command.downgrade(cfg, "0007")
    assert "permission_decisions" not in inspect(old).get_table_names()
    assert "task_id" not in {c["name"] for c in inspect(old).get_columns("permission_requests")}
