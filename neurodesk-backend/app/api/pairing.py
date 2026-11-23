"""Secure QR pairing of a PC with the phone.

  desktop  POST /pairing/requests {device_id}        -> {pairing_id, code, expires_at}; the QR shows these
  phone    POST /pairing/claim {pairing_id, code}    -> the PC's name, to confirm with the user
  phone    POST /pairing/requests/{id}/approve       -> a device credential is created (only its hash is kept)
  desktop  GET  /pairing/requests/{id}               -> status; once approved, the credential, exactly once

The QR never carries a login token, a password or a permanent secret: only a random one-time code that
expires after PAIRING_TTL and is refused after MAX_ATTEMPTS wrong tries. The phone must be signed in to the
same account that registered the PC. The credential can be rotated and revoked (see /devices).
"""

import hashlib
import hmac
import secrets
from datetime import datetime, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_db, get_current_user
from app.core.config import settings
from app.database.models import Device, PairingRequest, User
from app.security import permission_service
from app.websocket.manager import manager
from app.websocket.protocol import build_message

router = APIRouter(prefix="/pairing", tags=["Pairing"])

PAIRING_TTL = timedelta(minutes=5)
MAX_ATTEMPTS = 5
_SHORT_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no 0/O/1/I: easy to read out and type


def new_short_code() -> str:
    """8 characters shown as XXXX-XXXX, typed by hand on the phone (manual connection)."""
    raw = "".join(secrets.choice(_SHORT_ALPHABET) for _ in range(8))
    return raw[:4] + "-" + raw[4:]


def _short_key(value: str) -> str:
    return "".join(c for c in (value or "").upper() if c.isalnum())


def hash_secret(value: str) -> str:
    return hmac.new(settings.SECRET_KEY.encode(), value.encode(), hashlib.sha256).hexdigest()


def issue_device_token(db: Session, device: Device) -> str:
    """A new credential for the PC; any earlier one stops working."""
    token = "ndt_" + secrets.token_urlsafe(32)
    device.token_hash = hash_secret(token)
    device.token_issued_at = datetime.utcnow()
    device.revoked_at = None
    db.commit()
    return token


def device_for_token(db: Session, device_id: int, token: str) -> Optional[Device]:
    if not token or not token.startswith("ndt_"):
        return None
    device = db.query(Device).filter(Device.id == device_id).first()
    if not device or not device.token_hash or device.revoked_at is not None:
        return None
    return device if hmac.compare_digest(device.token_hash, hash_secret(token)) else None


def _iso(d):
    return d.isoformat() + "Z" if d else None


def _expire_if_due(db: Session, req: PairingRequest) -> None:
    if req.status in ("pending", "claimed") and datetime.utcnow() > req.expires_at:
        req.status = "expired"
        req.issued_token = None
        db.commit()


def _owned(db: Session, user: User, pairing_id: str) -> PairingRequest:
    req = db.query(PairingRequest).filter(PairingRequest.id == pairing_id, PairingRequest.user_id == user.id).first()
    if not req:
        raise HTTPException(status_code=404, detail="Pairing request not found")
    _expire_if_due(db, req)
    return req


class PairingCreate(BaseModel):
    device_id: int


class PairingClaim(BaseModel):
    pairing_id: str = Field(max_length=64)
    code: str = Field(max_length=64)


@router.post("/requests", status_code=201)
def create_request(body: PairingCreate, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    """Called by the desktop app. Any earlier unused code for this PC stops working."""
    device = db.query(Device).filter(Device.id == body.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    for old in (
        db.query(PairingRequest)
        .filter(PairingRequest.device_id == device.id, PairingRequest.status.in_(("pending", "claimed")))
        .all()
    ):
        old.status = "expired"
    code = secrets.token_urlsafe(24)
    short = new_short_code()
    req = PairingRequest(
        id=secrets.token_urlsafe(16),
        user_id=user.id,
        device_id=device.id,
        code_hash=hash_secret(code),
        short_hash=hash_secret(_short_key(short)),
        expires_at=datetime.utcnow() + PAIRING_TTL,
    )
    db.add(req)
    db.commit()
    permission_service.log_audit(db, user.id, "pairing_created", result="allowed", device_id=device.id)
    return {
        "pairing_id": req.id,
        "code": code,
        "short_code": short,
        "expires_at": _iso(req.expires_at),
        "device_id": device.id,
    }


@router.get("/requests/{pairing_id}")
def get_request(pairing_id: str, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    """Polled by the desktop app. After approval it returns the device credential once, then never again."""
    req = _owned(db, user, pairing_id)
    out = {"pairing_id": req.id, "status": req.status, "device_id": req.device_id, "expires_at": _iso(req.expires_at)}
    if req.status == "approved" and req.issued_token:
        out["device_token"] = req.issued_token
        req.issued_token = None
        req.status = "delivered"
        db.commit()
        out["status"] = "delivered"
    return out


@router.post("/claim")
async def claim(body: PairingClaim, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    """The phone scanned the QR. Checks the code and shows which PC it is, so the user can approve it."""
    req = db.query(PairingRequest).filter(PairingRequest.id == body.pairing_id).first()
    if not req:
        raise HTTPException(status_code=404, detail="This pairing code is not valid. Show a new QR code on the PC.")
    _expire_if_due(db, req)
    if req.status != "pending":
        detail = {
            "expired": "This QR code has expired. Show a new one on the PC.",
            "claimed": "This QR code has already been scanned.",
        }.get(req.status, "This QR code has already been used.")
        raise HTTPException(status_code=410, detail=detail)
    if not hmac.compare_digest(req.code_hash, hash_secret(body.code)):
        req.attempts = (req.attempts or 0) + 1
        if req.attempts >= MAX_ATTEMPTS:
            req.status = "expired"
        db.commit()
        raise HTTPException(status_code=403, detail="This pairing code is not valid. Show a new QR code on the PC.")
    return await _finish_claim(db, req, user)


async def _finish_claim(db: Session, req: PairingRequest, user: User):
    if req.user_id != user.id:
        # never pair a phone with someone else's PC; the code is spent so it cannot be retried
        req.status = "rejected"
        db.commit()
        permission_service.log_audit(
            db, user.id, "pairing_refused", result="denied", device_id=req.device_id, detail="different account"
        )
        raise HTTPException(
            status_code=403,
            detail="This PC is signed in to a different NeuroDesk account. Sign in to the same account on both.",
        )
    req.status = "claimed"
    req.claimed_at = datetime.utcnow()
    db.commit()
    device = db.query(Device).filter(Device.id == req.device_id).first()
    await manager.send_to_device(build_message("pairing.claimed", {"pairing_id": req.id}), req.device_id)
    return {
        "pairing_id": req.id,
        "status": req.status,
        "device": {"id": device.id, "name": device.device_name, "os": device.os} if device else None,
    }


class PairingClaimShort(BaseModel):
    short_code: str = Field(max_length=32)


@router.post("/claim-code")
async def claim_by_short_code(
    body: PairingClaimShort, db: Session = Depends(get_db), user: User = Depends(get_current_user)
):
    """Manual connection: the phone typed the short code shown on the PC. Only this account's open requests are looked at, and
    every wrong try counts against all of them, so a code cannot be guessed (5 tries, then a new one is needed)."""
    key = _short_key(body.short_code)
    open_reqs = (
        db.query(PairingRequest).filter(PairingRequest.user_id == user.id, PairingRequest.status == "pending").all()
    )
    for r in open_reqs:
        _expire_if_due(db, r)
    open_reqs = [r for r in open_reqs if r.status == "pending"]
    hit = (
        next((r for r in open_reqs if r.short_hash and hmac.compare_digest(r.short_hash, hash_secret(key))), None)
        if len(key) == 8
        else None
    )
    if hit is None:
        for r in open_reqs:
            r.attempts = (r.attempts or 0) + 1
            if r.attempts >= MAX_ATTEMPTS:
                r.status = "expired"
        db.commit()
        raise HTTPException(
            status_code=403,
            detail="That code is not right. Check the code on your PC (same NeuroDesk account on both) or show a new one.",
        )
    return await _finish_claim(db, hit, user)


@router.post("/requests/{pairing_id}/approve")
async def approve(pairing_id: str, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    req = _owned(db, user, pairing_id)
    if req.status != "claimed":
        raise HTTPException(
            status_code=409,
            detail="Scan the QR code first." if req.status == "pending" else "This pairing is no longer open.",
        )
    device = db.query(Device).filter(Device.id == req.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Device not found")
    req.issued_token = issue_device_token(db, device)
    req.status = "approved"
    req.approved_at = datetime.utcnow()
    db.commit()
    permission_service.log_audit(db, user.id, "device_paired", result="allowed", device_id=device.id)
    # the desktop collects the credential itself (GET /pairing/requests/{id}); the event carries no secret
    await manager.send_to_device(build_message("pairing.approved", {"pairing_id": req.id}), device.id)
    return {"status": "approved", "device_id": device.id}


@router.post("/requests/{pairing_id}/reject")
async def reject(pairing_id: str, db: Session = Depends(get_db), user: User = Depends(get_current_user)):
    req = _owned(db, user, pairing_id)
    if req.status in ("pending", "claimed"):
        req.status = "rejected"
        db.commit()
        await manager.send_to_device(build_message("pairing.rejected", {"pairing_id": req.id}), req.device_id)
    return {"status": req.status}
