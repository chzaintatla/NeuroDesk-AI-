import json
from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy import or_
from sqlalchemy.orm import Session

from app.api.deps import get_db, get_current_user, get_user_or_device_owner
from app.database.models import User, Permission, PermissionRequest, Command, AuditLog
from app.schemas.permission_schema import (
    PermissionOut, PermissionUpdate, PermissionRequestOut, PermissionDecision, AuditLogOut,
)
from app.security import permission_service
from app.services.dispatch_service import send_task, finish_in_conversation
from app.websocket.manager import manager
from app.websocket.protocol import build_message

from app.services.event_service import emit_event

router = APIRouter(prefix="/permissions", tags=["Permissions"])


@router.get("/settings", response_model=list[PermissionOut])
def get_settings(db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Current policy for every resource category, falling back to system defaults
    for categories the user hasn't customized yet."""
    stored = {
        p.category: p.mode
        for p in db.query(Permission).filter(Permission.user_id == current_user.id).all()
    }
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
        .filter(PermissionRequest.user_id == current_user.id, PermissionRequest.status == "pending",
                or_(PermissionRequest.expires_at.is_(None), PermissionRequest.expires_at > datetime.utcnow()))
        .order_by(PermissionRequest.created_at.desc())
        .all()
    )


@router.get("/requests/{request_id}")
def get_request(request_id: int, db: Session = Depends(get_db), actor: tuple = Depends(get_user_or_device_owner)):
    """One request's state (what an app waiting on the user's answer polls). Past its expiry, "expired"."""
    current_user, _ = actor
    request = db.query(PermissionRequest).filter(PermissionRequest.id == request_id, PermissionRequest.user_id == current_user.id).first()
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
):
    """User answers an Allow Once / Always Allow / Deny prompt from the mobile or
    desktop app. Allowing dispatches the command to the target device over the
    same WebSocket used for everything else."""
    request = (
        db.query(PermissionRequest)
        .filter(PermissionRequest.id == request_id, PermissionRequest.user_id == current_user.id)
        .first()
    )
    if not request:
        raise HTTPException(status_code=404, detail="Permission request not found")
    if request.status != "pending":
        raise HTTPException(status_code=409, detail=f"Request already resolved as {request.status}")
    if request.expires_at is not None and request.expires_at < datetime.utcnow():
        # too late: the background sweep cancels the task; never run it on a stale approval
        raise HTTPException(status_code=410, detail="This approval request has expired. Ask again if you still want it done.")

    command = db.query(Command).filter(Command.id == request.command_id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    if request.category == "external":
        # a prompt from an app NeuroDesk is driving (Claude Code): the answer is passed to the app, which is still
        # running and asking; the task itself is not sent again
        allowed = decision.decision in ("allow_once", "allow_session", "always_allow")
        request.status = "allowed_once" if allowed else "denied"
        request.resolved_at = datetime.utcnow()
        if command.status == "awaiting_permission":
            command.status = "running"
        db.commit()
        await emit_event(db, command, "permission_granted" if allowed else "permission_denied",
                         "You allowed it" if allowed else "You denied it")
        permission_service.log_audit(db, current_user.id, "external_permission_" + ("allowed" if allowed else "denied"),
                                     result="allowed" if allowed else "denied", category="external", command_id=command.id)
        await manager.send_to_device(build_message("permission.resolved", {"command_id": command.id, "request_id": request.id,
                                                                           "decision": request.status}, task_id=str(command.id)), command.device_id)
        return {"message": "Allowed" if allowed else "Denied", "status": request.status}

    if decision.decision == "deny":
        request.status = "denied"
        command.status = "denied"
        db.commit()
        await emit_event(db, command, "permission_denied", "You denied this task")
        await finish_in_conversation(db, command, "denied", "")
        permission_service.log_audit(
            db, current_user.id, "permission_denied", result="denied",
            category=request.category, command_id=command.id,
        )
    elif decision.decision in ("allow_once", "allow_session", "always_allow"):
        request.status = {"allow_once": "allowed_once", "allow_session": "allowed_session", "always_allow": "always_allowed"}[decision.decision]
        # Critical actions are asked about every time whatever is stored here (see permission_service.evaluate).
        if decision.decision == "always_allow":
            permission_service.set_mode(db, current_user.id, request.category, "always_allow")
        elif decision.decision == "allow_session":
            permission_service.set_mode(db, current_user.id, request.category, "always_allow",
                                        expires_at=datetime.utcnow() + permission_service.SESSION_LENGTH)

        command.status = "pending"
        permission_service.log_audit(
            db, current_user.id, "permission_granted", result="allowed",
            category=request.category, command_id=command.id, detail=decision.decision,
        )
        try:
            plan = json.loads(command.execution_plan or "{}")
        except Exception:
            plan = {}
        db.commit()  # status must be 'pending' in the DB before the desktop can report back
        await emit_event(db, command, "permission_granted", "You approved this task")
        await send_task(command, plan, db)
    else:
        raise HTTPException(status_code=400, detail="decision must be allow_once, allow_session, always_allow or deny")

    request.resolved_at = datetime.utcnow()
    db.commit()
    return {"message": "Permission request resolved", "status": request.status}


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
