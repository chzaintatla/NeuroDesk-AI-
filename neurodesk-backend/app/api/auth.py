import re
from datetime import timedelta
from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy import func
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.core.security import hash_password, verify_password, create_access_token
from app.core.config import settings
from app.database.models import User
from app.services.email_service import send_verification_email
from app.services.otp_service import issue_otp, check_otp, seconds_until_resend
from app.schemas.user_schema import UserCreate
from pydantic import BaseModel

router = APIRouter(
    prefix="/auth",
    tags=["Authentication"]
)

EMAIL_REGEX = r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$'
PASSWORD_REGEX = r'^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$'

class OTPVerifyRequest(BaseModel):
    email: str
    otp: str

class ResendOTPRequest(BaseModel):
    email: str

def _normalize_email(email: str) -> str:
    return (email or "").strip().lower()

@router.post("/register")
def register(user: UserCreate, db: Session = Depends(get_db)):
    email = _normalize_email(user.email)
    if not re.match(EMAIL_REGEX, email):
        raise HTTPException(status_code=400, detail="Invalid email format")
    if not re.match(PASSWORD_REGEX, user.password):
        raise HTTPException(status_code=400, detail="Password must be at least 8 characters long, contain an uppercase letter, a lowercase letter, a digit, and a special character.")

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
        new_user = User(name=user.name, email=email, password=hash_password(user.password), is_verified=0)
        db.add(new_user)

    otp = issue_otp(new_user)
    db.commit()
    db.refresh(new_user)

    email_sent = send_verification_email(email, otp)
    return {
        "message": "User registered. Please verify your email." if email_sent
                   else "User registered, but the verification email could not be sent. Use resend to try again.",
        "user_id": new_user.id,
        "email_sent": email_sent,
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
def resend_otp(req: ResendOTPRequest, db: Session = Depends(get_db)):
    generic = {"message": "If this email has a pending registration, a new verification code has been sent."}
    user = db.query(User).filter(User.email == _normalize_email(req.email)).first()
    if not user or user.is_verified:
        return generic  # same answer either way: don't reveal which emails are registered

    wait = seconds_until_resend(user)
    if wait > 0:
        raise HTTPException(status_code=429, detail=f"Please wait {wait} seconds before requesting another code.")

    otp = issue_otp(user)
    db.commit()
    email_sent = send_verification_email(user.email, otp)
    if not email_sent:
        raise HTTPException(status_code=503, detail="Could not send the verification email right now. Please try again shortly.")
    return {**generic, "expires_in_minutes": settings.OTP_EXPIRE_MINUTES}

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
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Please verify your email before logging in."
        )
    
    access_token_expires = timedelta(days=30)
    access_token = create_access_token(
        data={"sub": user.email}, expires_delta=access_token_expires
    )
    return {"access_token": access_token, "token_type": "bearer"}

@router.post("/logout")
def logout(current_user: User = Depends(get_current_user)):
    return {"message": "Logged out successfully"}

@router.post("/refresh-token")
def refresh_token(current_user: User = Depends(get_current_user)):
    access_token_expires = timedelta(days=30)
    access_token = create_access_token(
        data={"sub": current_user.email}, expires_delta=access_token_expires
    )
    return {"access_token": access_token, "token_type": "bearer"}

@router.get("/profile")
def get_profile(current_user: User = Depends(get_current_user)):
    return {
        "id": current_user.id,
        "name": current_user.name,
        "email": current_user.email
    }

@router.put("/update-profile")
def update_profile(name: str, current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    current_user.name = name
    db.commit()
    db.refresh(current_user)
    return {"message": "Profile updated", "name": current_user.name}
