"""Task steps: the step-by-step record of a task (task_steps), written as each step is sent and finishes."""

import json
from datetime import datetime
from typing import Optional

from sqlalchemy.orm import Session

from app.database.models import Command, TaskStep

DONE = ("completed", "failed", "cancelled", "denied")


def _plan(command: Command) -> dict:
    try:
        return json.loads(command.execution_plan or "{}")
    except Exception:
        return {}


def root_of(db: Session, command_id: Optional[int]) -> Optional[int]:
    if command_id is None:
        return None
    step = db.query(TaskStep).filter(TaskStep.command_id == command_id).first()
    return step.task_id if step else command_id


def record(db: Session, command: Command, chained_from: Optional[int] = None) -> Optional[TaskStep]:
    """Adds the step for a command just created by the orchestrator (once)."""
    if command is None or command.id is None:
        return None
    if db.query(TaskStep).filter(TaskStep.command_id == command.id).first():
        return None
    plan = _plan(command)
    seq = plan.get("sequence") or {}
    step = TaskStep(
        task_id=root_of(db, chained_from) or command.id,
        command_id=command.id,
        step_number=int(seq.get("index", 0)) + 1,
        action=(command.command or "")[:300],
        tool_name=plan.get("registry_tool") or f"{plan.get('tool', 'general')}.{plan.get('action', 'execute')}",
        status=command.status or "pending",
        input_data=json.dumps(plan.get("arguments") or {}),
    )
    if step.status in DONE:
        step.completed_at = datetime.utcnow()
    db.add(step)
    db.commit()
    return step


def update(db: Session, command: Command, status: str, result: Optional[dict] = None) -> None:
    step = db.query(TaskStep).filter(TaskStep.command_id == command.id).first()
    if step is None:
        return
    step.status = status
    now = datetime.utcnow()
    if status == "running" and step.started_at is None:
        step.started_at = now
    if status in DONE:
        step.started_at = step.started_at or now
        step.completed_at = now
        if result is not None:
            step.output_data = json.dumps(result)[:20000]
    db.commit()


def steps_of(db: Session, command_id: int) -> list:
    root = root_of(db, command_id)
    rows = db.query(TaskStep).filter(TaskStep.task_id == root).order_by(TaskStep.id).all()

    def iso(d):
        return d.isoformat() + "Z" if d else None

    def js(t):
        try:
            return json.loads(t) if t else None
        except Exception:
            return None

    return [
        {
            "id": r.id,
            "task_id": r.task_id,
            "command_id": r.command_id,
            "step_number": r.step_number,
            "action": r.action,
            "tool_name": r.tool_name,
            "status": r.status,
            "input_data": js(r.input_data),
            "output_data": js(r.output_data),
            "started_at": iso(r.started_at),
            "completed_at": iso(r.completed_at),
        }
        for r in rows
    ]
