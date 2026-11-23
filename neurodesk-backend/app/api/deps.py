from fastapi import Depends, Header, HTTPException, status
from fastapi.security import OAuth2PasswordBearer
from sqlalchemy.orm import Session
from app.database.db import SessionLocal
from app.database.models import User
from app.core.security import decode_access_token

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="auth/login")


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def get_current_user(token: str = Depends(oauth2_scheme), db: Session = Depends(get_db)):
    payload = decode_access_token(token)
    if not payload:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Could not validate credentials",
            headers={"WWW-Authenticate": "Bearer"},
        )
    email: str = payload.get("sub")
    if email is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Could not validate credentials",
            headers={"WWW-Authenticate": "Bearer"},
        )
    user = db.query(User).filter(User.email == email).first()
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Could not validate credentials",
            headers={"WWW-Authenticate": "Bearer"},
        )
    if getattr(user, "status", "active") == "suspended":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN, detail="This account is suspended. Please contact support."
        )
    return user


_optional_bearer = OAuth2PasswordBearer(tokenUrl="auth/login", auto_error=False)


def get_user_or_device_owner(
    token: str = Depends(_optional_bearer),
    db: Session = Depends(get_db),
    x_device_token: str = Header(default=None),
    x_device_id: int = Header(default=None),
):
    """The signed-in user (JWT), or — for a PC reporting on its own, e.g. after the user's login token
    expired — the owner of the paired PC whose credential is in X-Device-Token / X-Device-Id.
    Returns (user, device_id or None); device_id limits what the PC may touch to its own tasks."""
    if token:
        payload = decode_access_token(token)
        if payload and payload.get("sub"):
            user = db.query(User).filter(User.email == payload["sub"]).first()
            if user:
                return user, None
    if x_device_token and x_device_id is not None:
        from app.api.pairing import device_for_token

        device = device_for_token(db, x_device_id, x_device_token)
        if device:
            user = db.query(User).filter(User.id == device.user_id).first()
            if user:
                return user, device.id
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )
