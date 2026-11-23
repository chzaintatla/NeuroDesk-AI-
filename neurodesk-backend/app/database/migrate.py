"""Tiny additive migration: create_all() creates missing tables but never adds
columns to tables that already exist (e.g. the live Render `users` table), so
add any new columns here. Safe to run on every startup."""

from sqlalchemy import inspect, text

# table -> {column: SQL type}
_NEW_COLUMNS = {
    "devices": {"token_hash": "VARCHAR", "token_issued_at": "TIMESTAMP", "revoked_at": "TIMESTAMP"},
    "commands": {"conversation_id": "INTEGER"},
    "pairing_requests": {"short_hash": "VARCHAR"},
    "permissions": {"expires_at": "TIMESTAMP"},
    "notifications": {"title": "VARCHAR", "kind": "VARCHAR", "created_at": "TIMESTAMP", "command_id": "INTEGER"},
    "users": {
        "avatar_url": "VARCHAR",
        "created_at": "TIMESTAMP",
        "otp_expires_at": "TIMESTAMP",
        "otp_sent_at": "TIMESTAMP",
        "otp_attempts": "INTEGER DEFAULT 0",
        "reset_code": "VARCHAR",
        "reset_expires_at": "TIMESTAMP",
        "reset_sent_at": "TIMESTAMP",
        "reset_attempts": "INTEGER DEFAULT 0",
    },
}


def add_missing_columns(engine) -> None:
    inspector = inspect(engine)
    for table, columns in _NEW_COLUMNS.items():
        if not inspector.has_table(table):
            continue
        existing = {c["name"] for c in inspector.get_columns(table)}
        for name, sql_type in columns.items():
            if name not in existing:
                with engine.begin() as conn:
                    conn.execute(text(f"ALTER TABLE {table} ADD COLUMN {name} {sql_type}"))
