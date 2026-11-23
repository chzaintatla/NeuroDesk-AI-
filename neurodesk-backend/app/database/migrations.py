"""Versioned schema migrations (Alembic), run on every startup: applies whatever revisions in
app/database/alembic/versions this database has not had yet. Add a new file there for every schema change."""

from pathlib import Path

from alembic import command
from alembic.config import Config

_DIR = Path(__file__).parent / "alembic"


def upgrade(engine) -> None:
    cfg = Config()
    cfg.set_main_option("script_location", str(_DIR))
    with engine.begin() as connection:
        cfg.attributes["connection"] = connection
        command.upgrade(cfg, "head")
