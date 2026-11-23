"""ExecutionGuard: the last check before a task is handed to the PC.

Every path that sends a task (a policy that allows it, a user's approval, a reconnecting PC, the older
/commands/{id}/confirm endpoint) goes through `authorize`. It re-reads the facts instead of trusting how the
caller got here, so no route can run something the user has not allowed:

  * the task was not cancelled or denied
  * the user's policy has not become "deny" since
  * if approval was needed: the newest request for the task was approved, is not pending/denied/expired/
    cancelled/invalidated, and the plan being sent is still the exact action that was approved
  * if no approval was needed: the policy really does allow it

It never approves anything and never treats a delivered or displayed request as an answer.
"""

from datetime import datetime

from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.database.models import Command, PermissionRequest
from app.security import permission_service
from app.services import approval_validator as av

_WHY = {
    "TASK_CLOSED": "This task was stopped or refused, so it will not run.",
    "POLICY_DENIED": "Your permission settings no longer allow this, so it will not run.",
    "APPROVAL_PENDING": "This task is waiting for your approval and has not been approved.",
    "NO_APPROVAL": "This task needs your approval and has not been approved.",
    "ACTION_CHANGED": "The task changed after you approved it, so it will not run. Ask again to review the new version.",
    "DENIED": "You denied this task, so it will not run.",
    "EXPIRED": "The approval request expired, so this will not run.",
    "CANCELLED": "The approval request was cancelled, so this will not run.",
    "INVALIDATED": "The approval is out of date because the task changed, so this will not run.",
    "APPROVAL_EXPIRED": "The approval is too old to use now, so this will not run. Ask again to approve it afresh.",
}


class ExecutionBlocked(HTTPException):
    """Raised instead of sending. It is an HTTP 403, so an endpoint that tries to send answers with it."""

    def __init__(self, code: str, message: str = ""):
        super().__init__(status_code=403, detail=message or _WHY.get(code, "This task is not allowed to run."))
        self.code = code


def check(db: Session, command: Command, plan: dict):
    """None when the task may be sent, else the reason code."""
    if command.status in ("cancelled", "denied"):
        return "TASK_CLOSED"
    decision, _category, _risk, _mode = permission_service.policy_decision(db, command.user_id, plan)
    if decision == "deny":
        return "POLICY_DENIED"
    latest = (
        db.query(PermissionRequest)
        .filter(PermissionRequest.command_id == command.id)
        .order_by(PermissionRequest.task_version.desc(), PermissionRequest.id.desc())
        .first()
    )
    if latest is None:
        return None if decision == "allow" else "NO_APPROVAL"
    if latest.status in av.APPROVED:
        if latest.approved_action_hash and latest.approved_action_hash != av.action_fingerprint(plan):
            return "ACTION_CHANGED"
        # an approval is for now, not for ever: a riskier task has a shorter window (a queued shutdown must not
        # run half an hour later because the PC was off)
        if (
            latest.resolved_at is not None
            and latest.category != "external"
            and datetime.utcnow() - latest.resolved_at > permission_service.approval_valid_for(latest.risk_level)
        ):
            return "APPROVAL_EXPIRED"
        return None
    return {
        "pending": "APPROVAL_PENDING",
        "denied": "DENIED",
        "expired": "EXPIRED",
        "cancelled": "CANCELLED",
        "invalidated": "INVALIDATED",
    }.get(latest.status, "NO_APPROVAL")


def authorize(db: Session, command: Command, plan: dict) -> None:
    """Raises ExecutionBlocked unless the task may be sent now. Every refusal is audited."""
    code = check(db, command, plan)
    if code is None:
        return
    permission_service.log_audit(
        db,
        command.user_id,
        "execution_blocked",
        result="denied",
        command_id=command.id,
        device_id=command.device_id,
        detail=code,
    )
    raise ExecutionBlocked(code)
