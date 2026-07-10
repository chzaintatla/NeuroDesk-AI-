"""Create a verified user + token for the live desktop-agent E2E test."""
import time, requests
from sqlalchemy import text
from app.database.db import engine

BASE = "http://127.0.0.1:8001"
email = f"e2e_{int(time.time())}@example.com"
pw = "Password@123"

requests.post(f"{BASE}/auth/register", json={"name": "E2E", "email": email, "password": pw})
with engine.connect() as c:
    otp = c.execute(text("SELECT otp_code FROM users WHERE email=:e"), {"e": email}).scalar()
requests.post(f"{BASE}/auth/verify-otp", json={"email": email, "otp": otp})
tok = requests.post(f"{BASE}/auth/login", data={"username": email, "password": pw}).json()["access_token"]

print("EMAIL=" + email)
print("PASSWORD=" + pw)
print("TOKEN=" + tok)
