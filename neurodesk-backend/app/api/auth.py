import re
from datetime import datetime, timedelta
from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, status
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy import func
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.core.security import hash_password, verify_password, create_access_token, decode_access_token
from app.core.config import settings
from app.database.models import User
from app.services.email_service import send_verification_email
from app.services.otp_service import issue_otp, check_otp, clear_code, seconds_until_resend
from app.schemas.user_schema import UserCreate
from pydantic import BaseModel

router = APIRouter(prefix="/auth", tags=["Authentication"])

EMAIL_REGEX = r"^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$"
PASSWORD_REGEX = r"^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$"


class OTPVerifyRequest(BaseModel):
    email: str
    otp: str


class ResendOTPRequest(BaseModel):
    email: str


def _normalize_email(email: str) -> str:
    return (email or "").strip().lower()


@router.post("/register")
def register(user: UserCreate, background: BackgroundTasks, db: Session = Depends(get_db)):
    email = _normalize_email(user.email)
    if not re.match(EMAIL_REGEX, email):
        raise HTTPException(status_code=400, detail="Invalid email format")
    if not re.match(PASSWORD_REGEX, user.password):
        raise HTTPException(
            status_code=400,
            detail="Password must be at least 8 characters long, contain an uppercase letter, a lowercase letter, a digit, and a special character.",
        )

    db_user = db.query(User).filter(User.email == email).first()
    if db_user and db_user.is_verified:
        raise HTTPException(status_code=400, detail="Email already registered")

    if db_user:
        # Signed up before but never verified (lost/expired code): let them start over
        # instead of locking the address forever.
        db_user.name = user.name
        db_user.password = hash_password(user.password)
        new_user = db_user
    else:
        new_user = User(
            name=user.name,
            email=email,
            password=hash_password(user.password),
            is_verified=0,
            created_at=datetime.utcnow(),
        )
        db.add(new_user)

    otp = issue_otp(new_user)
    db.commit()
    db.refresh(new_user)

    # Sent after the response goes out, so the app moves to the code screen instantly.
    # If delivery fails the user taps "Resend" (failures are logged server-side).
    background.add_task(send_verification_email, email, otp)
    return {
        "message": "User registered. A verification code is on its way to your email.",
        "user_id": new_user.id,
        "email_queued": True,
        "expires_in_minutes": settings.OTP_EXPIRE_MINUTES,
    }


@router.post("/verify-otp")
@router.post("/verify-email")
def verify_otp(req: OTPVerifyRequest, db: Session = Depends(get_db)):
    user = db.query(User).filter(User.email == _normalize_email(req.email)).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    if user.is_verified:
        return {"message": "User already verified"}

    result = check_otp(user, req.otp)
    db.commit()  # persists the failed-attempt counter
    if result == "expired":
        raise HTTPException(status_code=400, detail="Verification code expired. Request a new one.")
    if result == "locked":
        raise HTTPException(status_code=429, detail="Too many incorrect attempts. Request a new code.")
    if result == "invalid":
        raise HTTPException(status_code=400, detail="Invalid OTP code")

    user.is_verified = 1
    user.otp_code = None
    user.otp_expires_at = None
    user.otp_attempts = 0
    db.commit()
    return {"message": "Email verified successfully. You can now login."}


@router.post("/resend-otp")
def resend_otp(req: ResendOTPRequest, background: BackgroundTasks, db: Session = Depends(get_db)):
    generic = {"message": "If this email has a pending registration, a new verification code has been sent."}
    user = db.query(User).filter(User.email == _normalize_email(req.email)).first()
    if not user or user.is_verified:
        return generic  # same answer either way: don't reveal which emails are registered

    wait = seconds_until_resend(user)
    if wait > 0:
        raise HTTPException(status_code=429, detail=f"Please wait {wait} seconds before requesting another code.")

    otp = issue_otp(user)
    db.commit()
    background.add_task(send_verification_email, user.email, otp)
    return {**generic, "expires_in_minutes": settings.OTP_EXPIRE_MINUTES}


# ---------------------------------------------------------------------------
# Forgot password: email a code -> verify it (get a short-lived token) -> set the new password
# ---------------------------------------------------------------------------


class ForgotPasswordRequest(BaseModel):
    email: str


class VerifyResetCodeRequest(BaseModel):
    email: str
    code: str


class ResetPasswordRequest(BaseModel):
    email: str
    reset_token: str
    new_password: str


_RESET_TOKEN_MINUTES = 10


@router.post("/forgot-password")
def forgot_password(req: ForgotPasswordRequest, background: BackgroundTasks, db: Session = Depends(get_db)):
    # Same answer whether or not the email exists (or is in cooldown): never reveal who has an account.
    generic = {
        "message": "If an account exists for this email, a reset code has been sent.",
        "expires_in_minutes": settings.OTP_EXPIRE_MINUTES,
    }
    user = db.query(User).filter(func.lower(User.email) == _normalize_email(req.email)).first()
    if not user or not user.is_verified or seconds_until_resend(user, "reset") > 0:
        return generic
    code = issue_otp(user, "reset")
    db.commit()
    background.add_task(send_verification_email, user.email, code, "reset")
    return generic


@router.post("/verify-reset-code")
def verify_reset_code(req: VerifyResetCodeRequest, db: Session = Depends(get_db)):
    user = db.query(User).filter(func.lower(User.email) == _normalize_email(req.email)).first()
    if not user:
        raise HTTPException(status_code=400, detail="Invalid or expired code")
    result = check_otp(user, req.code, "reset")
    db.commit()  # persists the failed-attempt counter
    if result == "expired":
        raise HTTPException(status_code=400, detail="This code has expired. Request a new one.")
    if result == "locked":
        raise HTTPException(status_code=429, detail="Too many incorrect attempts. Request a new code.")
    if result == "invalid":
        raise HTTPException(status_code=400, detail="Invalid code")
    # The code is spent: hand back a short-lived token for the final step. It is tied to this
    # particular reset request, so it stops working once the password is changed.
    clear_code(user, "reset")
    db.commit()
    token = create_access_token(
        data={
            "sub": user.email,
            "purpose": "pwd_reset",
            "n": int(user.reset_sent_at.timestamp()) if user.reset_sent_at else 0,
        },
        expires_delta=timedelta(minutes=_RESET_TOKEN_MINUTES),
    )
    return {"reset_token": token, "expires_in_minutes": _RESET_TOKEN_MINUTES}


@router.post("/reset-password")
def reset_password(req: ResetPasswordRequest, db: Session = Depends(get_db)):
    bad = HTTPException(status_code=400, detail="This reset link has expired. Please start again.")
    payload = decode_access_token(req.reset_token)
    if (
        not payload
        or payload.get("purpose") != "pwd_reset"
        or (payload.get("sub") or "").lower() != _normalize_email(req.email)
    ):
        raise bad
    user = db.query(User).filter(func.lower(User.email) == _normalize_email(req.email)).first()
    if not user:
        raise bad
    sent = int(user.reset_sent_at.timestamp()) if user.reset_sent_at else 0
    if payload.get("n") != sent:
        raise bad  # already used (or superseded by a newer request)
    if not re.match(PASSWORD_REGEX, req.new_password):
        raise HTTPException(
            status_code=400,
            detail="Password must be at least 8 characters long, contain an uppercase letter, a lowercase letter, a digit, and a special character.",
        )

    user.password = hash_password(req.new_password)
    user.reset_sent_at = None  # invalidates the token
    clear_code(user, "reset")
    db.commit()
    return {"message": "Password updated. You can now sign in with your new password."}


@router.post("/login")
def login(form_data: OAuth2PasswordRequestForm = Depends(), db: Session = Depends(get_db)):
    user = db.query(User).filter(func.lower(User.email) == _normalize_email(form_data.username)).first()
    if not user or not verify_password(form_data.password, user.password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect email or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if not user.is_verified:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Please verify your email before logging in.")
    if user.status == "suspended":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN, detail="This account is suspended. Please contact support."
        )

    access_token_expires = timedelta(days=30)
    access_token = create_access_token(data={"sub": user.email}, expires_delta=access_token_expires)
    return {"access_token": access_token, "token_type": "bearer"}


@router.post("/logout")
def logout(current_user: User = Depends(get_current_user)):
    return {"message": "Logged out successfully"}


@router.post("/refresh-token")
def refresh_token(current_user: User = Depends(get_current_user)):
    access_token_expires = timedelta(days=30)
    access_token = create_access_token(data={"sub": current_user.email}, expires_delta=access_token_expires)
    return {"access_token": access_token, "token_type": "bearer"}


@router.get("/profile")
def get_profile(current_user: User = Depends(get_current_user)):
    return {
        "id": current_user.id,
        "name": current_user.name,
        "email": current_user.email,
        "created_at": current_user.created_at.isoformat() + "Z" if current_user.created_at else None,
        "avatar_url": current_user.avatar_url,
    }


class ChangePasswordRequest(BaseModel):
    current_password: str
    new_password: str


_PASSWORD_TRIES = {}  # user id -> (window start, wrong current passwords): 5 wrong guesses an hour
_PASSWORD_TRIES_MAX, _PASSWORD_TRIES_SECONDS = 5, 3600


@router.post("/change-password")
def change_password(
    req: ChangePasswordRequest, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    """Signed in, knows the current password: sets a new one with the same rules as sign-up. (Forgot it: /auth/forgot-password.)"""
    import time

    now = time.time()
    since, wrong = _PASSWORD_TRIES.get(current_user.id, (now, 0))
    if now - since > _PASSWORD_TRIES_SECONDS:
        since, wrong = now, 0
    if wrong >= _PASSWORD_TRIES_MAX:
        raise HTTPException(
            status_code=429,
            detail="Too many wrong attempts. Try again in an hour, or reset your password with an email code.",
        )
    if not verify_password(req.current_password, current_user.password):
        _PASSWORD_TRIES[current_user.id] = (since, wrong + 1)
        raise HTTPException(status_code=400, detail="Your current password is not correct.")
    if not re.match(PASSWORD_REGEX, req.new_password):
        raise HTTPException(
            status_code=400,
            detail="Password must be at least 8 characters long, contain an uppercase letter, a lowercase letter, a digit, and a special character.",
        )
    if req.new_password == req.current_password:
        raise HTTPException(status_code=400, detail="The new password must be different from the current one.")
    current_user.password = hash_password(req.new_password)
    db.commit()
    _PASSWORD_TRIES.pop(current_user.id, None)
    return {"message": "Password changed."}


@router.put("/update-profile")
def update_profile(name: str, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    current_user.name = name
    db.commit()
    db.refresh(current_user)
    return {"message": "Profile updated", "name": current_user.name}
