"""ApprovalValidator: the only place a permission decision is accepted.

The apps display requests; this module decides whether an answer counts. Hiding or disabling a button in
Flutter is not a security boundary, so everything is checked here, on the server:

  * the request belongs to the signed-in user, and to the task it names (a reused request id cannot approve
    a different task)
  * it is still open: not answered, expired, cancelled or invalidated; its task is still waiting for it
  * an approval is for the EXACT action that was shown: if the plan changed since (a fingerprint over every
    material field), the old request is invalidated and a new one is sent for review
  * exactly one final decision per request, even if approve and reject arrive at the same moment (an atomic
    "pending -> answered" update plus a unique key on permission_decisions)
  * a repeated click with the same answer is accepted again without doing anything twice; a conflicting
    one is refused

A delivery acknowledgement ("displayed") is never a decision, and nothing here ever approves because time ran
out or no screen was available.
"""

import hashlib
import json
from dataclasses import dataclass
from datetime import datetime
from typing import Optional

from sqlalchemy import update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.database.models import Command, PermissionDecision as DecisionRow, PermissionRequest
from app.security import permission_service
from app.services import permission_audit, permission_events

DECISIONS = {
    "allow_once": "allowed_once",
    "allow_session": "allowed_session",
    "always_allow": "always_allowed",
    "deny": "denied",
}
APPROVED = ("allowed_once", "allowed_session", "always_allowed")
CLOSED = ("denied", "expired", "cancelled", "invalidated") + APPROVED

# A task whose details keep changing after each review is not being reviewed, it is being worn down: after this
# many versions the task is cancelled instead of asking again.
MAX_VERSIONS = 3

# Fields of a plan that do not change WHAT is done, only how it is routed or sequenced. Everything else is
# material: the script, the target, the tool, its arguments, the PC. Changing any of it needs a new approval.
_NOT_MATERIAL = {
    "origin",
    "sequence",
    "calls",
    "next_index",
    "chained_from",
    "chained_from_allowed",
    "screenshot_target",
    "origin_text",
    "resume",
    "auto_screenshot",
}


class DecisionError(Exception):
    """A decision that is refused. `status_code` is what the API answers with; `code` is for the apps."""

    def __init__(self, status_code: int, detail: str, code: str = "CONFLICT", new_request_id: Optional[int] = None):
        super().__init__(detail)
        self.status_code, self.detail, self.code, self.new_request_id = status_code, detail, code, new_request_id


@dataclass
class Outcome:
    request: PermissionRequest
    command: Command
    plan: dict
    decision: str  # allow_once | allow_session | always_allow | deny
    approved: bool
    repeated: bool = False  # this exact answer had already been accepted: nothing more to do


def action_fingerprint(plan: dict) -> str:
    material = {k: v for k, v in (plan or {}).items() if k not in _NOT_MATERIAL}
    return hashlib.sha256(json.dumps(material, sort_keys=True, default=str, separators=(",", ":")).encode()).hexdigest()


def pin_action(req: PermissionRequest, plan: dict) -> None:
    """Fix the action the user is being asked to approve. `approved_action_hash` is checked again at the
    decision and once more just before the task is sent (see execution_guard)."""
    req.approved_action_hash = action_fingerprint(plan)


def _plan_of(command: Command) -> dict:
    try:
        return json.loads(command.execution_plan or "{}")
    except Exception:
        return {}


def _same_answer(req: PermissionRequest, row: Optional[DecisionRow], wanted: str) -> Optional[bool]:
    """True: already answered the same way. False: answered differently. None: not answered."""
    if row is not None:
        return row.decision == wanted
    if req.status in APPROVED:  # answered before decisions were recorded in their own table
        return wanted != "deny"
    if req.status == "denied":
        return wanted == "deny"
    return None


def _refuse_closed(req: PermissionRequest) -> DecisionError:
    if req.status == "expired":
        return DecisionError(410, "This approval request has expired. Ask again if you still want it done.", "EXPIRED")
    if req.status == "invalidated":
        return DecisionError(
            409,
            "This request is out of date: the task changed after it was shown. A new request replaces it.",
            "INVALIDATED",
        )
    if req.status == "cancelled":
        return DecisionError(409, "This request was cancelled, so it can no longer be answered.", "CANCELLED")
    return DecisionError(409, f"Request already resolved as {req.status}", "ALREADY_RESOLVED")


def _outcome_if_repeat(db: Session, req: PermissionRequest, command: Command, plan: dict, wanted: str) -> Outcome:
    """The request is no longer open. A repeat of the accepted answer succeeds quietly; anything else is refused."""
    row = db.query(DecisionRow).filter(DecisionRow.permission_request_id == req.id).first()
    same = _same_answer(req, row, wanted)
    if same:
        return Outcome(req, command, plan, wanted, wanted != "deny", repeated=True)
    if same is False:
        raise DecisionError(409, f"Request already resolved as {req.status}", "ALREADY_RESOLVED")
    raise _refuse_closed(req)


def _is_latest_version(db: Session, req: PermissionRequest) -> bool:
    newer = (
        db.query(PermissionRequest.id)
        .filter(
            PermissionRequest.command_id == req.command_id, PermissionRequest.task_version > (req.task_version or 1)
        )
        .first()
    )
    return newer is None


async def invalidate_and_reissue(
    db: Session, req: PermissionRequest, command: Command, plan: dict, reason: str
) -> Optional[PermissionRequest]:
    """The task is no longer what the user was shown. The old request is closed as invalidated and a fresh one
    for the changed action is routed to the same place, so the new details get their own review."""
    from app.services import permission_routing  # here: routing imports this package's audit service

    res = db.execute(
        update(PermissionRequest)
        .where(PermissionRequest.id == req.id, PermissionRequest.status == "pending")
        .values(status="invalidated", resolved_at=datetime.utcnow())
    )
    db.commit()
    if res.rowcount != 1:
        return None
    db.refresh(req)
    permission_audit.record(db, req, "invalidated", from_status="pending", to_status="invalidated", detail=reason)
    await permission_events.publish(req, "invalidated", reason="the task changed after it was shown")

    new = PermissionRequest(
        user_id=req.user_id,
        command_id=req.command_id,
        category=req.category,
        risk_level=req.risk_level,
        reason=req.reason,
        expires_at=datetime.utcnow() + permission_service.expiry_for(req.risk_level),
    )
    db.add(new)
    db.commit()
    db.refresh(new)
    new.task_version = (req.task_version or 1) + 1
    origin = plan.get("origin") if isinstance(plan.get("origin"), dict) else {}
    permission_routing.prepare(db, new, command, plan, origin, {"risk": req.risk_level, "category": req.category})
    new.task_version = (req.task_version or 1) + 1  # prepare() starts a request at version 1
    pin_action(new, plan)
    db.commit()
    await permission_routing.deliver_request(
        db,
        new,
        command,
        plan,
        {
            "ui_route": new.preferred_ui_route,
            "fallback_ui_route": new.fallback_ui_route,
            "execution_requirement": new.execution_requirement,
        },
        {"reissued": True},
    )
    return new


async def _cancel_for_changes(db: Session, req: PermissionRequest, command: Command) -> None:
    from app.services.dispatch_service import finish_in_conversation  # here: dispatch imports this module's neighbours

    res = db.execute(
        update(PermissionRequest)
        .where(PermissionRequest.id == req.id, PermissionRequest.status == "pending")
        .values(status="invalidated", resolved_at=datetime.utcnow())
    )
    db.commit()
    if res.rowcount == 1:
        db.refresh(req)
        permission_audit.record(
            db,
            req,
            "invalidated",
            from_status="pending",
            to_status="invalidated",
            detail="too many changes; task cancelled",
        )
        await permission_events.publish(req, "invalidated", reason="the task changed too many times")
    command.status = "cancelled"
    db.commit()
    await finish_in_conversation(
        db, command, "cancelled", "This task kept changing after it was shown to you, so it was cancelled and not run."
    )


async def decide(db: Session, user_id: int, request_id: int, decision: str, device_id: Optional[int] = None) -> Outcome:
    """Accept or refuse one answer. Raises DecisionError when it does not count."""
    if decision not in DECISIONS:
        raise DecisionError(400, "decision must be allow_once, allow_session, always_allow or deny", "BAD_DECISION")
    approving = decision != "deny"

    # 1. whose request, and which task: another user's request looks exactly like a missing one
    req = (
        db.query(PermissionRequest)
        .filter(PermissionRequest.id == request_id, PermissionRequest.user_id == user_id)
        .first()
    )
    if req is None:
        raise DecisionError(404, "Permission request not found", "NOT_FOUND")
    command = db.query(Command).filter(Command.id == req.command_id, Command.user_id == user_id).first()
    if command is None:
        raise DecisionError(404, "Command not found", "NOT_FOUND")
    if req.task_id is not None and req.task_id != command.id:
        raise DecisionError(409, "This request does not belong to that task.", "WRONG_TASK")
    plan = _plan_of(command)

    # 2. already answered (or closed)? a repeat of the same answer is fine, a different one is not
    if req.status != "pending":
        return _outcome_if_repeat(db, req, command, plan, decision)

    # 3. too late: let the sweeper do what it does (expire it and cancel the task), then refuse
    if req.expires_at is not None and req.expires_at < datetime.utcnow():
        from app.services import sweeper

        await sweeper.expire_requests(db, datetime.utcnow())
        db.refresh(req)
        permission_audit.record(
            db,
            req,
            "expired",
            from_status="pending",
            to_status="expired",
            device_id=device_id,
            detail="answered after it expired",
        )
        raise DecisionError(410, "This approval request has expired. Ask again if you still want it done.", "EXPIRED")

    external = req.category == "external"  # an app NeuroDesk is driving asks mid-task; the task itself is running
    if not external:
        # 4. the task must still be waiting for exactly this question
        if command.status != "awaiting_permission":
            res = db.execute(
                update(PermissionRequest)
                .where(PermissionRequest.id == req.id, PermissionRequest.status == "pending")
                .values(status="cancelled", resolved_at=datetime.utcnow())
            )
            db.commit()
            if res.rowcount == 1:
                db.refresh(req)
                permission_audit.record(
                    db,
                    req,
                    "cancelled",
                    from_status="pending",
                    to_status="cancelled",
                    device_id=device_id,
                    detail=f"task was {command.status}",
                )
            raise DecisionError(409, "This task is no longer waiting for approval.", "TASK_NOT_WAITING")
        # 5. an approval is for what was shown: not an older question, and not a plan that has changed since
        if approving:
            if not _is_latest_version(db, req):
                raise DecisionError(409, "A newer request replaced this one.", "SUPERSEDED")
            if req.approved_action_hash and req.approved_action_hash != action_fingerprint(plan):
                if (req.task_version or 1) >= MAX_VERSIONS:
                    await _cancel_for_changes(db, req, command)
                    raise DecisionError(
                        409,
                        "This task kept changing after it was shown to you, so it was cancelled. Ask again if you still want it.",
                        "TOO_MANY_CHANGES",
                    )
                new = await invalidate_and_reissue(
                    db, req, command, plan, "the task changed after the request was shown"
                )
                raise DecisionError(
                    409,
                    "The task changed after it was shown to you, so that approval was not used. A new request was sent for you to review.",
                    "ACTION_CHANGED",
                    new_request_id=new.id if new else None,
                )

    # 6. the one winning decision: an atomic claim, then the unique decision row
    now = datetime.utcnow()
    res = db.execute(
        update(PermissionRequest)
        .where(PermissionRequest.id == req.id, PermissionRequest.status == "pending")
        .values(status=DECISIONS[decision], resolved_at=now, responded_by_device_id=device_id)
    )
    if res.rowcount != 1:  # somebody answered between our read and our write
        db.rollback()
        db.refresh(req)
        return _outcome_if_repeat(db, req, command, plan, decision)
    db.add(
        DecisionRow(
            permission_request_id=req.id,
            user_id=user_id,
            device_id=device_id,
            decision=decision,
            approved_action_hash=req.approved_action_hash if approving else None,
            task_version=req.task_version,
            created_at=now,
        )
    )
    try:
        db.commit()
    except IntegrityError:  # the unique key caught a second decision
        db.rollback()
        db.refresh(req)
        return _outcome_if_repeat(db, req, command, plan, decision)
    db.refresh(req)
    permission_audit.record(
        db,
        req,
        "approved" if approving else "rejected",
        from_status="pending",
        to_status=req.status,
        device_id=device_id,
        detail=decision,
    )
    return Outcome(req, command, plan, decision, approving)


def close_open_requests(db: Session, command_id: int, new_status: str = "cancelled", reason: str = "") -> list:
    """The task ended (stopped, failed, cancelled) while a question about it was open: close the question so it can
    no longer be answered. Never approves anything."""
    ids = []
    for req in (
        db.query(PermissionRequest)
        .filter(PermissionRequest.command_id == command_id, PermissionRequest.status == "pending")
        .all()
    ):
        res = db.execute(
            update(PermissionRequest)
            .where(PermissionRequest.id == req.id, PermissionRequest.status == "pending")
            .values(status=new_status, resolved_at=datetime.utcnow())
        )
        db.commit()
        if res.rowcount == 1:
            db.refresh(req)
            permission_audit.record(
                db, req, new_status, from_status="pending", to_status=new_status, detail=reason or "task ended"
            )
            ids.append(req)
    return ids
