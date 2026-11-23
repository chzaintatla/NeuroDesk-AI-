from datetime import datetime
from typing import Optional
from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel
from sqlalchemy import or_
from sqlalchemy.orm import Session

from app.api.deps import get_db, get_current_user, get_user_or_device_owner
from app.database.models import User, Permission, PermissionRequest, Command, AuditLog
from app.schemas.permission_schema import (
    PermissionOut,
    PermissionUpdate,
    PermissionRequestOut,
    PermissionDecision,
    AuditLogOut,
)
from fastapi.responses import JSONResponse
from app.database.models import Device, PermissionDecision as DecisionRow
from app.security import permission_service
from app.services import (
    approval_validator,
    conversation_service,
    permission_audit,
    permission_events,
    permission_routing,
)
from app.services.execution_guard import ExecutionBlocked
from app.services.dispatch_service import send_task, finish_in_conversation
from app.websocket.manager import manager
from app.websocket.protocol import build_message

from app.services.event_service import emit_event

router = APIRouter(prefix="/permissions", tags=["Permissions"])


@router.get("/settings", response_model=list[PermissionOut])
def get_settings(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Current policy for every resource category, falling back to system defaults
    for categories the user hasn't customized yet."""
    stored = {p.category: p.mode for p in db.query(Permission).filter(Permission.user_id == current_user.id).all()}
    return [
        PermissionOut(category=c, mode=stored.get(c, permission_service.DEFAULT_MODES[c]))
        for c in permission_service.CATEGORIES
    ]


@router.put("/settings", response_model=PermissionOut)
def update_settings(
    update: PermissionUpdate,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    if update.category not in permission_service.CATEGORIES:
        raise HTTPException(status_code=400, detail="Unknown category")
    if update.mode not in permission_service.VALID_MODES:
        raise HTTPException(status_code=400, detail="Unknown mode")
    row = permission_service.set_mode(db, current_user.id, update.category, update.mode)
    return PermissionOut(category=row.category, mode=row.mode)


@router.get("/requests/pending", response_model=list[PermissionRequestOut])
def get_pending_requests(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    return (
        db.query(PermissionRequest)
        .filter(
            PermissionRequest.user_id == current_user.id,
            PermissionRequest.status == "pending",
            or_(PermissionRequest.expires_at.is_(None), PermissionRequest.expires_at > datetime.utcnow()),
        )
        .order_by(PermissionRequest.created_at.desc())
        .all()
    )


@router.get("/requests/{request_id}")
def get_request(request_id: int, db: Session = Depends(get_db), actor: tuple = Depends(get_user_or_device_owner)):
    """One request's state (what an app waiting on the user's answer polls). Past its expiry, "expired"."""
    current_user, _ = actor
    request = (
        db.query(PermissionRequest)
        .filter(PermissionRequest.id == request_id, PermissionRequest.user_id == current_user.id)
        .first()
    )
    if not request:
        raise HTTPException(status_code=404, detail="Permission request not found")
    status = request.status
    if status == "pending" and request.expires_at is not None and request.expires_at < datetime.utcnow():
        status = "expired"
    return {"id": request.id, "status": status, "command_id": request.command_id}


@router.post("/requests/{request_id}/respond")
async def respond_to_request(
    request_id: int,
    decision: PermissionDecision,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    x_nd_device: Optional[str] = Header(default=None),
):
    """User answers an Allow Once / Allow for session / Always Allow / Deny prompt from the mobile or desktop app
    (the original endpoint; /approve and /reject below do the same thing)."""
    return await _answer(db, current_user, request_id, decision.decision, x_nd_device)


async def _answer(db: Session, current_user: User, request_id: int, decision: str, x_nd_device: Optional[str]):
    """The validator (services/approval_validator.py) decides whether the answer counts: whose request it is, that
    it is still open and unexpired, that the task is the one that was shown, that the action has not changed
    since, and that only one final answer is ever accepted. Only then is anything done."""
    device_id = int(x_nd_device) if (x_nd_device or "").isdigit() else None
    if (
        device_id is not None
        and not db.query(Device.id).filter(Device.id == device_id, Device.user_id == current_user.id).first()
    ):
        device_id = None  # a device that is not the user's is not recorded as the one that answered
    try:
        out = await approval_validator.decide(db, current_user.id, request_id, decision, device_id)
    except approval_validator.DecisionError as e:
        return JSONResponse(
            status_code=e.status_code, content={"detail": e.detail, "code": e.code, "new_request_id": e.new_request_id}
        )

    request, command, plan = out.request, out.command, out.plan
    if out.repeated:  # the same answer again (a double tap, a retry): accepted, nothing is done twice
        return {
            "message": "Permission request resolved",
            "status": request.status,
            "repeated": True,
            "request": permission_routing.request_out(request),
        }

    if request.category == "external":
        # a prompt from an app NeuroDesk is driving (Claude Code): the answer is passed to the app, which is still
        # running and asking; the task itself is not sent again
        allowed = out.approved
        if command.status == "awaiting_permission":
            command.status = "running"
        db.commit()
        await emit_event(
            db,
            command,
            "permission_granted" if allowed else "permission_denied",
            "You allowed it" if allowed else "You denied it",
        )
        permission_service.log_audit(
            db,
            current_user.id,
            "external_permission_" + ("allowed" if allowed else "denied"),
            result="allowed" if allowed else "denied",
            category="external",
            command_id=command.id,
        )
        await manager.send_to_device(
            build_message(
                "permission.resolved",
                {"command_id": command.id, "request_id": request.id, "decision": request.status},
                task_id=str(command.id),
            ),
            command.device_id,
        )
        await permission_events.publish(
            request, "approved" if allowed else "rejected", responded_by_device_id=device_id
        )
        return {
            "message": "Allowed" if allowed else "Denied",
            "status": request.status,
            "request": permission_routing.request_out(request),
        }

    if not out.approved:
        command.status = "denied"
        db.commit()
        await emit_event(db, command, "permission_denied", "You denied this task")
        await finish_in_conversation(db, command, "denied", "")
        permission_service.log_audit(
            db,
            current_user.id,
            "permission_denied",
            result="denied",
            category=request.category,
            command_id=command.id,
        )
        await permission_events.publish(request, "rejected", responded_by_device_id=device_id)
        return {
            "message": "Permission request resolved",
            "status": request.status,
            "request": permission_routing.request_out(request),
        }

    # Critical actions are asked about every time whatever is stored here (see permission_service.evaluate).
    if out.decision == "always_allow":
        permission_service.set_mode(db, current_user.id, request.category, "always_allow")
    elif out.decision == "allow_session":
        permission_service.set_mode(
            db,
            current_user.id,
            request.category,
            "always_allow",
            expires_at=datetime.utcnow() + permission_service.SESSION_LENGTH,
        )
    command.status = "pending"
    permission_service.log_audit(
        db,
        current_user.id,
        "permission_granted",
        result="allowed",
        category=request.category,
        command_id=command.id,
        detail=out.decision,
    )
    db.commit()  # status must be 'pending' in the DB before the desktop can report back
    await emit_event(db, command, "permission_granted", "You approved this task")
    try:
        await send_task(command, plan, db)
    except ExecutionBlocked as e:  # the last check refused it (e.g. the settings changed a moment ago)
        command.status = "cancelled"
        db.commit()
        await emit_event(db, command, "execution_blocked", e.detail)
        await finish_in_conversation(db, command, "cancelled", e.detail)
        return JSONResponse(status_code=409, content={"detail": e.detail, "code": e.code})
    await permission_events.publish(request, "approved", responded_by_device_id=device_id, decision=out.decision)
    await _announce_local_step(db, current_user, command, request)
    return {
        "message": "Permission request resolved",
        "status": request.status,
        "request": permission_routing.request_out(request),
    }


async def _announce_local_step(db: Session, user: User, command: Command, request: PermissionRequest) -> None:
    """Approving in NeuroDesk is not the same as Windows allowing it. When the task also needs the person at the PC
    (the UAC administrator prompt, or another confirmation only the PC can take), say so now: otherwise the task
    would look stuck, or look as if approving here had already granted the rights."""
    text = {
        "os_elevation": "Approved here. Windows will now show its administrator prompt (UAC) on the PC. Someone at the PC has to accept it; "
        "approving here does not give administrator rights, and nothing runs with them until it is accepted. "
        "If it is declined or ignored, the task does not run.",
        "local_confirmation": "Approved here. This step also needs a confirmation on the PC itself; nothing continues until it is given there.",
    }.get(request.execution_requirement or "")
    if text is None:
        return
    await emit_event(db, command, "waiting_local_confirmation", text)
    await manager.send_to_device(
        build_message(
            "task.progress",
            {
                "command_id": command.id,
                "status": "running",
                "progress": text,
                "conversation_id": command.conversation_id,
            },
            task_id=str(command.id),
        ),
        command.device_id,
    )
    if command.conversation_id:
        conv = conversation_service.get_owned(db, user.id, command.conversation_id)
        if conv is not None:
            msg = conversation_service.add_message(
                db, conv, "assistant", text, "text", command.id, {"status": "waiting_local_confirmation"}
            )
            await conversation_service.push_message(db, user.id, msg)


@router.get("/audit-log", response_model=list[AuditLogOut])
def get_audit_log(
    limit: int = 100,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    return (
        db.query(AuditLog)
        .filter(AuditLog.user_id == current_user.id)
        .order_by(AuditLog.created_at.desc())
        .limit(min(limit, 500))
        .all()
    )


# ---------------------------------------------------------------- pending approvals, one request, and its lifecycle
# (declared last: "/{request_id}" must not capture "/pending", "/settings" or "/audit-log")


class ApproveIn(BaseModel):
    mode: str = "once"  # once | session | always


class AcknowledgeIn(BaseModel):
    status: str = "displayed"  # delivered | displayed -- a report that the app has it; never an approval


def _own_request(db: Session, user: User, request_id: int) -> PermissionRequest:
    req = (
        db.query(PermissionRequest)
        .filter(PermissionRequest.id == request_id, PermissionRequest.user_id == user.id)
        .first()
    )
    if req is None:
        raise HTTPException(status_code=404, detail="Permission request not found")
    return req


@router.get("/pending")
def pending_approvals(
    device_id: Optional[int] = None,
    platform: Optional[str] = None,
    conversation_id: Optional[int] = None,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    x_nd_platform: Optional[str] = Header(default=None),
):
    """The open approval questions, read from the database (the source of truth): what an app shows in its pending
    approvals list and fetches again after it reconnects or restarts. With `platform` (or the app's own
    X-ND-Platform header) only the questions that app should show."""
    if (
        device_id is not None
        and not db.query(Device.id).filter(Device.id == device_id, Device.user_id == current_user.id).first()
    ):
        raise HTTPException(status_code=404, detail="Device not found")
    wanted = (platform or x_nd_platform or "").lower()
    return permission_routing.get_pending_requests(
        db,
        current_user.id,
        device_id=device_id,
        platform=wanted if wanted in permission_routing.PLATFORMS else None,
        conversation_id=conversation_id,
    )


@router.get("/{request_id}")
def get_permission(request_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """One request: what it asks, where it was shown, its state, and the steps it went through."""
    req = _own_request(db, current_user, request_id)
    out = permission_routing.request_out(req)
    if req.status == "pending" and req.expires_at is not None and req.expires_at < datetime.utcnow():
        out["status"] = "expired"  # past its time; the sweep records it within a minute
    row = db.query(DecisionRow).filter(DecisionRow.permission_request_id == req.id).first()
    out["decision"] = (
        {
            "decision": row.decision,
            "device_id": row.device_id,
            "at": row.created_at.isoformat() + "Z" if row.created_at else None,
        }
        if row
        else None
    )
    out["trail"] = permission_audit.trail(db, req.id)
    return out


@router.post("/{request_id}/approve")
async def approve_request(
    request_id: int,
    body: Optional[ApproveIn] = None,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    x_nd_device: Optional[str] = Header(default=None),
):
    mode = (body.mode if body else "once").lower()
    decision = {"once": "allow_once", "session": "allow_session", "always": "always_allow"}.get(mode)
    if decision is None:
        raise HTTPException(status_code=400, detail="mode must be once, session or always")
    return await _answer(db, current_user, request_id, decision, x_nd_device)


@router.post("/{request_id}/reject")
async def reject_request(
    request_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    x_nd_device: Optional[str] = Header(default=None),
):
    return await _answer(db, current_user, request_id, "deny", x_nd_device)


@router.post("/{request_id}/acknowledge")
async def acknowledge_request(
    request_id: int,
    body: Optional[AcknowledgeIn] = None,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    x_nd_device: Optional[str] = Header(default=None),
):
    """The app says it received (`delivered`) or is showing (`displayed`) the request. This only tracks delivery:
    it never approves, and it changes nothing once the request has been answered."""
    status = (body.status if body else "displayed").lower()
    if status not in ("delivered", "displayed"):
        raise HTTPException(status_code=400, detail="status must be delivered or displayed")
    req = _own_request(db, current_user, request_id)
    device_id = int(x_nd_device) if (x_nd_device or "").isdigit() else None
    before = req.routing_status
    permission_routing.record_delivery_status(db, req.id, status, device_id=device_id)
    db.refresh(req)
    if req.routing_status != before:
        await permission_events.publish(req, "displayed" if req.routing_status == "displayed" else "delivered")
    return {"request_id": req.id, "status": req.status, "routing_status": req.routing_status}


@router.post("/{request_id}/cancel")
async def cancel_request(
    request_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)
):
    """Withdraw an open request. The task it was holding is cancelled too (it must never run on an old question).
    Repeating this on a request that is already cancelled is fine; one that was answered cannot be cancelled."""
    req = _own_request(db, current_user, request_id)
    if req.status == "cancelled":
        return {"message": "Already cancelled", "status": "cancelled", "request": permission_routing.request_out(req)}
    if req.status != "pending":
        raise HTTPException(status_code=409, detail=f"Request already resolved as {req.status}")
    command = db.query(Command).filter(Command.id == req.command_id, Command.user_id == current_user.id).first()
    approval_validator.close_open_requests(db, req.command_id, "cancelled", "cancelled by the user")
    db.refresh(req)
    await permission_events.publish(req, "cancelled", reason="cancelled by the user")
    if command is not None and req.category == "external":
        if command.status == "awaiting_permission":
            command.status = "running"  # an app's own prompt: the app goes on without that action
            db.commit()
    elif command is not None and command.status == "awaiting_permission":
        command.status = "cancelled"
        db.commit()
        await emit_event(db, command, "cancelled", "You cancelled the approval request")
        await finish_in_conversation(
            db, command, "cancelled", "You cancelled the approval request, so this was not run."
        )
    permission_service.log_audit(
        db,
        current_user.id,
        "permission_cancelled",
        result="denied",
        category=req.category,
        command_id=req.command_id,
        detail="request cancelled by the user",
    )
    return {"message": "Cancelled", "status": req.status, "request": permission_routing.request_out(req)}
