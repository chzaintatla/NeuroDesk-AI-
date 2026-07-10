"""
Fetch the verification OTP for an account registered via the desktop/mobile app
(local testing helper — no email server needed).

Usage:
    venv\\Scripts\\python.exe get_otp.py                 # show 5 most recent users
    venv\\Scripts\\python.exe get_otp.py user@email.com   # show OTP for one email
"""
import sys
from sqlalchemy import text
from app.database.db import engine


def main():
    with engine.connect() as conn:
        if len(sys.argv) > 1:
            email = sys.argv[1]
            row = conn.execute(
                text("SELECT id, name, email, otp_code, is_verified FROM users WHERE email = :e"),
                {"e": email},
            ).first()
            if not row:
                print(f"No user found with email {email}")
                return
            print(f"id={row[0]}  name={row[1]}  email={row[2]}")
            print(f"OTP={row[3]}   verified={'YES' if row[4] else 'NO'}")
        else:
            rows = conn.execute(
                text("SELECT id, name, email, otp_code, is_verified FROM users ORDER BY id DESC LIMIT 5")
            ).all()
            print(f"{'id':<4}{'email':<35}{'OTP':<10}{'verified'}")
            print("-" * 60)
            for r in rows:
                print(f"{r[0]:<4}{r[2]:<35}{str(r[3] or '-'):<10}{'YES' if r[4] else 'NO'}")


if __name__ == "__main__":
    main()
