"""Entry point for hosts that run `uvicorn main:app` from the repo root (e.g. Render's default).
The application itself lives in app/main.py, so `uvicorn app.main:app` works too."""
from app.main import app  # noqa: F401
