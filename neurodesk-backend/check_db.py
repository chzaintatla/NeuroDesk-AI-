from app.database.db import Base, engine
from app.database import models
from sqlalchemy import text

print('Connecting to:', engine.url)
Base.metadata.create_all(bind=engine)
print('create_all done')

with engine.connect() as conn:
    result = conn.execute(text("SELECT tablename FROM pg_tables WHERE schemaname='public'"))
    tables = [r[0] for r in result]
    print('Tables found in NeuroDeskAI/public:', tables)
