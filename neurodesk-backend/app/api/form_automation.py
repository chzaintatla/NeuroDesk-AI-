"""Form automation endpoints. The backend itself checks the approval and the draft version before a submission is
allowed; a disabled button in an app is not what protects the user."""

from typing import Any, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, get_db
from app.database.models import Conversation, FormSession, User
from app.services import form_service as fs, form_vault

router = APIRouter(prefix="/form-automation", tags=["Form automation"])


def _err(exc: fs.FormError):
    return HTTPException(status_code=exc.status, detail={"code": exc.code, "message": exc.message})


def _session(db: Session, user: User, sid: int) -> FormSession:
    try:
        return fs.owned(db, user, sid)
    except fs.FormError as exc:
        raise _err(exc)


def session_out(db: Session, s: FormSession) -> dict:
    atts = fs.attachments_of(db, s)
    return {
        "id": s.id,
        "conversation_id": s.conversation_id,
        "task_id": s.task_id,
        "device_id": s.device_id,
        "form_url": s.form_url,
        "final_url": s.final_url,
        "form_title": s.form_title,
        "domain": s.domain,
        "workflow_status": s.workflow_status,
        "status_reason": s.status_reason,
        "schema_version": s.schema_version,
        "draft_version": s.draft_version,
        "approved": bool(s.approved_draft_hash),
        "approval_timestamp": s.approval_timestamp.isoformat() + "Z" if s.approval_timestamp else None,
        "submitted_timestamp": s.submitted_timestamp.isoformat() + "Z" if s.submitted_timestamp else None,
        "confirmation_reference": s.confirmation_reference,
        "field_count": len(fs.fields_of(db, s)),
        "attachment_count": len(atts),
        "risk": fs._load(s.risk_json, []),
        "created_at": s.created_at.isoformat() + "Z" if s.created_at else None,
        "updated_at": s.updated_at.isoformat() + "Z" if s.updated_at else None,
    }


class SessionIn(BaseModel):
    conversation_id: int
    url: str = Field(..., max_length=2000)
    instructions: str = Field("", max_length=4000)


@router.post("/sessions")
async def create_session(body: SessionIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    conv = (
        db.query(Conversation).filter(Conversation.id == body.conversation_id, Conversation.user_id == user.id).first()
    )
    if conv is None:
        raise HTTPException(status_code=404, detail={"code": "not_found", "message": "Conversation not found."})
    if not conv.browser_device_id:
        raise HTTPException(
            status_code=409,
            detail={
                "code": "no_browser",
                "message": 'Choose a browser profile in this chat first (say "browser automation").',
            },
        )
    try:
        s = await fs.start(db, user, conv, conv.browser_device_id, body.url, body.instructions)
    except fs.FormError as exc:
        raise _err(exc)
    return session_out(db, s)


@router.get("/sessions")
def list_sessions(
    conversation_id: Optional[int] = None, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    q = db.query(FormSession).filter(FormSession.user_id == user.id)
    if conversation_id:
        q = q.filter(FormSession.conversation_id == conversation_id)
    return [session_out(db, s) for s in q.order_by(FormSession.id.desc()).limit(50)]


@router.get("/sessions/{session_id}")
def get_session(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return session_out(db, _session(db, user, session_id))


@router.post("/sessions/{session_id}/discover")
async def discover(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _session(db, user, session_id)
    try:
        await fs.retry(db, user, s)
    except fs.FormError as exc:
        raise _err(exc)
    return session_out(db, s)


@router.get("/sessions/{session_id}/fields")
def fields(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _session(db, user, session_id)
    return fs.review(db, s)["fields"]


class FieldIn(BaseModel):
    value: Any


@router.patch("/sessions/{session_id}/fields/{field_key}")
async def patch_field(
    session_id: int,
    field_key: str,
    body: FieldIn,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    s = _session(db, user, session_id)
    try:
        await fs.set_field(db, user, s, field_key, body.value)
    except fs.FormError as exc:
        raise _err(exc)
    return session_out(db, s)


class AttachmentIn(BaseModel):
    field_key: str
    source: str  # pc | chat
    path: Optional[str] = Field(None, max_length=1000)  # a path ON THE USER'S PC (only the Windows agent opens it)
    file_id: Optional[str] = Field(None, max_length=64)  # a file already uploaded in the chat


@router.post("/sessions/{session_id}/attachments")
async def add_attachment(
    session_id: int, body: AttachmentIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    s = _session(db, user, session_id)
    try:
        a = await fs.add_attachment(db, user, s, body.field_key, body.source, body.path, body.file_id)
    except fs.FormError as exc:
        raise _err(exc)
    return {
        "id": a.id,
        "field": a.field_key,
        "name": a.original_filename,
        "source": a.source,
        "status": a.upload_status,
        "draft_version": s.draft_version,
    }


@router.delete("/sessions/{session_id}/attachments/{attachment_id}")
async def remove_attachment(
    session_id: int, attachment_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    s = _session(db, user, session_id)
    from app.database.models import FormAttachment

    a = db.query(FormAttachment).filter(FormAttachment.id == attachment_id, FormAttachment.session_id == s.id).first()
    if a is None:
        raise HTTPException(status_code=404, detail={"code": "not_found", "message": "Attachment not found."})
    db.delete(a)
    db.commit()
    await fs.bump_draft(db, s, "file removed")
    return {"ok": True, "draft_version": s.draft_version}


@router.post("/sessions/{session_id}/validate")
async def validate(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _session(db, user, session_id)
    try:
        await fs.revalidate(db, user, s)
    except fs.FormError as exc:
        raise _err(exc)
    return session_out(db, s)


@router.get("/sessions/{session_id}/review")
def get_review(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return fs.review(db, _session(db, user, session_id))


@router.get("/sessions/{session_id}/pages")
def get_pages(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Every page read so far with its answers (page-by-page view for the final review and for reconnecting clients)."""
    s = _session(db, user, session_id)
    r = fs.review(db, s)
    pages = {}
    for f in r["fields"]:
        pages.setdefault(f["page"], []).append(
            {
                k: f[k]
                for k in ("key", "label", "type", "required", "display", "validation", "options", "low_confidence")
            }
        )
    return {
        "session_id": s.id,
        "status": s.workflow_status,
        "current_page": fs.current_page(db, s),
        "total_pages_known": fs.total_pages(db, s),
        "pages": [{"page": n, "fields": fl} for n, fl in sorted(pages.items())],
    }


@router.post("/sessions/{session_id}/pages/confirm")
async def confirm_page(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The user confirms the answers on the current page; only then does the form's Next button get pressed."""
    s = _session(db, user, session_id)
    try:
        await fs.confirm_page(db, user, s)
    except fs.FormError as exc:
        raise _err(exc)
    return session_out(db, s)


class ApproveIn(BaseModel):
    draft_version: int
    final_confirm: bool = False


@router.post("/sessions/{session_id}/approve")
async def approve(
    session_id: int, body: ApproveIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    s = _session(db, user, session_id)
    try:
        ap = await fs.approve(db, user, s, body.draft_version, body.final_confirm)
    except fs.FormError as exc:
        raise _err(exc)
    return {
        "approval_id": ap.id,
        "draft_version": ap.draft_version,
        "expires_at": ap.expires_at.isoformat() + "Z",
        "message": "Approved. Submitting will send exactly this draft.",
    }


@router.post("/sessions/{session_id}/submit")
async def submit(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _session(db, user, session_id)
    try:
        await fs.submit(db, user, s)
    except fs.FormError as exc:
        raise _err(exc)
    return session_out(db, s)


@router.post("/sessions/{session_id}/cancel")
async def cancel(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _session(db, user, session_id)
    await fs.cancel(db, user, s)
    return session_out(db, s)


@router.get("/sessions/{session_id}/result")
def result(session_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    s = _session(db, user, session_id)
    return {
        "status": s.workflow_status,
        "reason": s.status_reason,
        "form_title": s.form_title,
        "domain": s.domain,
        "final_url": s.final_url,
        "submitted_at": s.submitted_timestamp.isoformat() + "Z" if s.submitted_timestamp else None,
        "confirmation_reference": s.confirmation_reference,
        "confirmed": s.workflow_status == "COMPLETED",
        "unknown": s.workflow_status == "RESULT_UNKNOWN",
        "files": [a.original_filename for a in fs.attachments_of(db, s)],
    }


# ---------------------------------------------------------------- saved details and templates (the user's own data)


class ProfileItemIn(BaseModel):
    label: str = Field(..., max_length=80)
    value: str = Field(..., max_length=2000)
    sensitive: Optional[bool] = None
    allow_auto_use: Optional[bool] = None


@router.get("/profile")
def list_profile(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return [form_vault.item_out(i) for i in form_vault.items(db, user)]


@router.put("/profile")
def save_profile_item(body: ProfileItemIn, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    try:
        return form_vault.item_out(
            form_vault.upsert(db, user, body.label, body.value, "user", body.sensitive, body.allow_auto_use)
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail={"code": "bad_item", "message": str(exc)})


@router.delete("/profile/{item_id}")
def delete_profile_item(item_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    if not form_vault.delete(db, user, item_id):
        raise HTTPException(status_code=404, detail={"code": "not_found", "message": "No such saved detail."})
    return {"ok": True}


@router.get("/templates")
def list_templates(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return [form_vault.template_out(t) for t in form_vault.templates_for(db, user)]


@router.delete("/templates/{template_id}")
def delete_template(template_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    t = next((x for x in form_vault.templates_for(db, user) if x.id == template_id), None)
    if t is None:
        raise HTTPException(status_code=404, detail={"code": "not_found", "message": "No such template."})
    db.delete(t)
    db.commit()
    return {"ok": True}
