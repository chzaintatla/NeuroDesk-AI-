from sqlalchemy import create_engine
from sqlalchemy.orm import declarative_base, sessionmaker
from app.core.config import settings

# Some hosts hand out "postgres://" URLs, which SQLAlchemy no longer accepts.
# And SQLAlchemy 2.1 maps a bare "postgresql://" to psycopg 3, while we ship
# psycopg2 — so pin the driver explicitly unless the URL already names one.
DATABASE_URL = settings.DATABASE_URL
for prefix in ("postgres://", "postgresql://"):
    if DATABASE_URL.startswith(prefix):
        DATABASE_URL = "postgresql+psycopg2://" + DATABASE_URL[len(prefix):]
        break

# For SQLite, add check_same_thread=False
if DATABASE_URL.startswith("sqlite"):
    engine = create_engine(
        DATABASE_URL,
        connect_args={"check_same_thread": False}
    )
else:
    # pre_ping: hosted Postgres drops idle connections; reconnect instead of erroring
    engine = create_engine(DATABASE_URL, pool_pre_ping=True)

SessionLocal = sessionmaker(
    autocommit=False,
    autoflush=False,
    bind=engine
)

Base = declarative_base()
