import os
import re
import random
import smtplib
from email.mime.text import MIMEText
from datetime import timedelta
from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy.orm import Session
from app.api.deps import get_db, get_current_user
from app.core.security import hash_password, verify_password, create_access_token
from app.database.models import User
from app.schemas.user_schema import UserCreate
from pydantic import BaseModel

router = APIRouter(
    prefix="/auth",
    tags=["Authentication"]
)

EMAIL_REGEX = r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$'
PASSWORD_REGEX = r'^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$'

def send_otp_email(to_email: str, otp: str):
    smtp_host = os.getenv("SMTP_HOST", "smtp.gmail.com")
    smtp_port = int(os.getenv("SMTP_PORT", "587"))
    smtp_user = os.getenv("SMTP_USER", "")
    smtp_password = os.getenv("SMTP_PASSWORD", "")

    if not smtp_user or not smtp_password:
        print(f"SMTP credentials missing. Mocking OTP send to {to_email}: {otp}")
        return

    try:
        msg = MIMEText(f"Your NeuroDesk AI Verification code is: {otp}")
        msg['Subject'] = 'NeuroDesk AI - Verify your email'
        msg['From'] = smtp_user
        msg['To'] = to_email

        server = smtplib.SMTP(smtp_host, smtp_port)
        server.starttls()
        server.login(smtp_user, smtp_password)
        server.send_message(msg)
        server.quit()
    except Exception as e:
        print(f"Failed to send email: {e}")

class OTPVerifyRequest(BaseModel):
    email: str
    otp: str

@router.post("/register")
def register(user: UserCreate, db: Session = Depends(get_db)):
    if not re.match(EMAIL_REGEX, user.email):
        raise HTTPException(status_code=400, detail="Invalid email format")
    if not re.match(PASSWORD_REGEX, user.password):
        raise HTTPException(status_code=400, detail="Password must be at least 8 characters long, contain an uppercase letter, a lowercase letter, a digit, and a special character.")

    db_user = db.query(User).filter(User.email == user.email).first()
    if db_user:
        raise HTTPException(status_code=400, detail="Email already registered")
    
    otp_code = str(random.randint(100000, 999999))
    hashed_pwd = hash_password(user.password)
    
    new_user = User(
        name=user.name, 
        email=user.email, 
        password=hashed_pwd,
        is_verified=0,
        otp_code=otp_code
    )
    db.add(new_user)
    db.commit()
    db.refresh(new_user)
    
    send_otp_email(user.email, otp_code)
    
    return {"message": "User registered. Please verify your email.", "user_id": new_user.id}

@router.post("/verify-otp")
def verify_otp(req: OTPVerifyRequest, db: Session = Depends(get_db)):
    user = db.query(User).filter(User.email == req.email).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    
    if user.is_verified:
        return {"message": "User already verified"}
        
    if user.otp_code != req.otp:
        raise HTTPException(status_code=400, detail="Invalid OTP code")
        
    user.is_verified = 1
    user.otp_code = None
    db.commit()
    return {"message": "Email verified successfully. You can now login."}

@router.post("/login")
def login(form_data: OAuth2PasswordRequestForm = Depends(), db: Session = Depends(get_db)):
    user = db.query(User).filter(User.email == form_data.username).first()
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
