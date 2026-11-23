"""Admin analytics for a chosen date range and the admin-managed Downloads list.

Split from portal_admin.py so the dashboard time-range selector and the download links have their own small module.
Permissions come from portal_service.PERMISSIONS and are enforced on the server for every request."""

import json
import re
from collections import Counter
from datetime import datetime, timedelta
from typing import Optional
from urllib.parse import urlparse

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_db
from app.api.portal import _iso
from app.api.portal_deps import perm
from app.database.models import Command, Device, User
from app.database.portal_models import AppDownload, PaymentRequest, Subscription, SupportTicket
from app.services import portal_service as ps

router = APIRouter(tags=["Portal admin"])
admin_router = APIRouter(prefix="/portal/admin")
public_router = APIRouter(prefix="/portal")


# ------------------------------------------------------------------ analytics
def _range(range_: str, start: Optional[str], end: Optional[str]):
    now = datetime.utcnow()
    today = now.replace(hour=0, minute=0, second=0, microsecond=0)
    if range_ == "custom":
        try:
            s = datetime.strptime(start or "", "%Y-%m-%d")
            e = datetime.strptime(end or "", "%Y-%m-%d") + timedelta(days=1)
        except ValueError:
            raise HTTPException(status_code=400, detail="Custom range needs start and end as YYYY-MM-DD.")
        if e <= s or (e - s).days > 366:
            raise HTTPException(status_code=400, detail="The range must be 1 to 366 days.")
        return s, e
    days = {"today": 1, "7d": 7, "30d": 30, "90d": 90}.get(range_)
    if not days:
        raise HTTPException(status_code=400, detail="range must be today, 7d, 30d, 90d or custom.")
    return today - timedelta(days=days - 1), today + timedelta(days=1)


def _series(counter: Counter, s: datetime, e: datetime) -> list:
    out = []
    for i in range((e - s).days):
        d = s + timedelta(days=i)
        out.append({"label": d.strftime("%m-%d"), "value": counter.get(d.strftime("%Y-%m-%d"), 0)})
    return out


def _by_day(dates) -> Counter:
    return Counter(d.strftime("%Y-%m-%d") for d in dates if d)


@admin_router.get("/analytics")
def analytics(
    range: str = "30d",
    start: Optional[str] = None,
    end: Optional[str] = None,
    db: Session = Depends(get_db),
    admin: User = Depends(perm("analytics.read")),
):
    """Counts for one date range. No e-mail text, files or chat content is read here."""
    s, e = _range(range, start, end)
    users = [r[0] for r in db.query(User.created_at).filter(User.created_at >= s, User.created_at < e).all()]
    subs = [
        r[0]
        for r in db.query(Subscription.created_at)
        .filter(Subscription.created_at >= s, Subscription.created_at < e)
        .all()
    ]
    pays = db.query(PaymentRequest).filter(PaymentRequest.created_at >= s, PaymentRequest.created_at < e).all()
    tickets = [
        r[0]
        for r in db.query(SupportTicket.created_at)
        .filter(SupportTicket.created_at >= s, SupportTicket.created_at < e)
        .all()
    ]
    cmds = (
        db.query(Command.status, Command.created_at, Command.execution_plan)
        .filter(Command.created_at >= s, Command.created_at < e)
        .limit(50000)
        .all()
    )
    status = Counter((c[0] or "unknown") for c in cmds)
    modules = Counter()
    for _, _, plan in cmds:
        try:
            modules[str((json.loads(plan or "{}") or {}).get("tool") or "chat")] += 1
        except (ValueError, AttributeError):
            modules["other"] += 1
    done, failed = status.get("completed", 0), status.get("failed", 0)
    revenue = Counter()
    for p in pays:
        if p.status == "approved":
            revenue[(p.reviewed_at or p.created_at).strftime("%Y-%m-%d")] += p.amount_cents
    since = datetime.utcnow() - timedelta(minutes=5)
    devices = db.query(Device).filter(Device.revoked_at.is_(None)).all()
    return {
        "from": s.strftime("%Y-%m-%d"),
        "to": (e - timedelta(days=1)).strftime("%Y-%m-%d"),
        "range": range,
        "totals": {
            "new_users": len(users),
            "new_subscriptions": len(subs),
            "payments": len(pays),
            "payments_approved": sum(1 for p in pays if p.status == "approved"),
            "payments_rejected": sum(1 for p in pays if p.status == "rejected"),
            "payments_pending": sum(1 for p in pays if p.status == "pending"),
            "revenue_cents": sum(revenue.values()),
            "tickets": len(tickets),
            "tasks": len(cmds),
            "tasks_completed": done,
            "tasks_failed": failed,
            "task_success_rate": round(100 * done / (done + failed), 1) if (done + failed) else None,
            "devices_registered": len(devices),
            "devices_online": sum(1 for d in devices if d.last_seen and d.last_seen >= since),
        },
        "series": {
            "registrations": _series(_by_day(users), s, e),
            "subscriptions": _series(_by_day(subs), s, e),
            "tickets": _series(_by_day(tickets), s, e),
            "tasks": _series(_by_day(c[1] for c in cmds), s, e),
            "revenue_cents": _series(revenue, s, e),
        },
        "breakdown": {
            "task_status": [{"label": k, "value": v} for k, v in status.most_common()],
            "task_modules": [{"label": k, "value": v} for k, v in modules.most_common(12)],
            "payment_status": [{"label": k, "value": v} for k, v in Counter(p.status for p in pays).items()],
        },
        "note": "Task counts come from the commands table. Only counts are shown; message and file contents are never read here.",
    }


# ------------------------------------------------------------------ downloads
PLATFORMS = ("windows", "android", "ios", "agent", "extension", "other")


class DownloadIn(BaseModel):
    platform: str
    title: str = Field(min_length=2, max_length=120)
    version: str = Field("", max_length=40)
    url: str = Field(max_length=500)
    sha256: str = Field("", max_length=64)
    size_mb: Optional[int] = Field(None, ge=0, le=100000)
    requirements: str = Field("", max_length=1000)
    release_notes: str = Field("", max_length=4000)
    released_at: Optional[str] = None
    is_published: bool = False
    sort_order: int = 0


def _out(d: AppDownload, admin: bool = False) -> dict:
    out = {
        "id": d.id,
        "platform": d.platform,
        "title": d.title,
        "version": d.version,
        "url": d.url,
        "sha256": d.sha256,
        "size_mb": d.size_mb,
        "requirements": d.requirements,
        "release_notes": d.release_notes,
        "released_at": _iso(d.released_at),
    }
    if admin:
        out.update({"is_published": bool(d.is_published), "sort_order": d.sort_order})
    return out


def _apply(d: AppDownload, body: DownloadIn) -> None:
    u = urlparse(body.url.strip())
    if body.platform not in PLATFORMS:
        raise HTTPException(status_code=400, detail="Unknown platform.")
    if u.scheme != "https" or not u.netloc:
        raise HTTPException(status_code=400, detail="The link must be a complete https:// address.")
    if body.sha256 and not re.fullmatch(r"[0-9a-fA-F]{64}", body.sha256):
        raise HTTPException(status_code=400, detail="The checksum must be 64 hexadecimal characters (SHA-256).")
    released = None
    if body.released_at:
        try:
            released = datetime.strptime(body.released_at[:10], "%Y-%m-%d")
        except ValueError:
            raise HTTPException(status_code=400, detail="released_at must be YYYY-MM-DD.")
    d.platform, d.title, d.version, d.url = body.platform, body.title.strip(), body.version.strip(), body.url.strip()
    d.sha256, d.size_mb, d.requirements, d.release_notes = (
        body.sha256.lower(),
        body.size_mb,
        body.requirements,
        body.release_notes,
    )
    d.released_at, d.is_published, d.sort_order = released, body.is_published, body.sort_order


@public_router.get("/downloads")
def public_downloads(db: Session = Depends(get_db)):
    """Only builds an administrator published. An empty list means there is no public download yet; nothing is invented."""
    rows = (
        db.query(AppDownload)
        .filter(AppDownload.is_published.is_(True))
        .order_by(AppDownload.sort_order, AppDownload.id.desc())
        .all()
    )
    return [_out(d) for d in rows]


@admin_router.get("/downloads")
def admin_downloads(db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    return [_out(d, True) for d in db.query(AppDownload).order_by(AppDownload.sort_order, AppDownload.id.desc()).all()]


@admin_router.post("/downloads", status_code=201)
def create_download(body: DownloadIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    d = AppDownload()
    _apply(d, body)
    db.add(d)
    db.flush()
    ps.audit(db, admin, "download.create", "download", d.id, f"{d.platform} {d.version} published={d.is_published}")
    db.commit()
    return _out(d, True)


@admin_router.put("/downloads/{download_id}")
def update_download(
    download_id: int, body: DownloadIn, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))
):
    d = db.get(AppDownload, download_id)
    if not d:
        raise HTTPException(status_code=404, detail="Not found")
    _apply(d, body)
    ps.audit(db, admin, "download.update", "download", d.id, f"{d.platform} {d.version} published={d.is_published}")
    db.commit()
    return _out(d, True)


@admin_router.delete("/downloads/{download_id}")
def delete_download(download_id: int, db: Session = Depends(get_db), admin: User = Depends(perm("content.manage"))):
    d = db.get(AppDownload, download_id)
    if not d:
        raise HTTPException(status_code=404, detail="Not found")
    ps.audit(db, admin, "download.delete", "download", d.id, f"{d.platform} {d.version}")
    db.delete(d)
    db.commit()
    return {"ok": True}


router.include_router(admin_router)
router.include_router(public_router)
