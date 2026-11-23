"""Alembic environment. Migrations run at startup from app.database.migrations.upgrade(), which passes
the live connection in; `alembic` on the command line is not needed (and no alembic.ini is kept)."""

from alembic import context

from app.database.db import Base, engine
import app.database.models  # noqa: F401  (registers every table on Base.metadata)

target_metadata = Base.metadata


def run_migrations_online() -> None:
    connection = context.config.attributes.get("connection")
    if connection is None:
        with engine.begin() as connection:
            context.configure(connection=connection, target_metadata=target_metadata)
            with context.begin_transaction():
                context.run_migrations()
        return
    context.configure(connection=connection, target_metadata=target_metadata)
    with context.begin_transaction():
        context.run_migrations()


run_migrations_online()
