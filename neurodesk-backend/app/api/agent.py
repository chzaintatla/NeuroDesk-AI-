from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import Command, TaskExecution, ExecutionLogs, Notification, Device, User
from app.schemas.master_schemas import AgentReport
from app.services.learning_service import record_outcome

router = APIRouter(prefix="/agent", tags=["Agent"])


@router.post("/report")
def agent_report(report: AgentReport, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    command = db.query(Command).filter(Command.id == report.command_id, Command.device_id == report.device_id).first()
    if not command:
        raise HTTPException(status_code=404, detail="Command not found")

    task_execution = (
        db.query(TaskExecution)
        .filter(TaskExecution.command_id == command.id)
        .order_by(TaskExecution.started_at.desc())
        .first()
    )
    if not task_execution:
        task_execution = TaskExecution(command_id=command.id, status=report.status, started_at=datetime.utcnow())
        db.add(task_execution)
    else:
        task_execution.status = report.status
        if report.status.lower() in ["completed", "failed", "done"]:
            task_execution.ended_at = datetime.utcnow()

    command.status = report.status
    if report.result:
        command.execution_plan = command.execution_plan or ""
        log = ExecutionLogs(command_id=command.id, log=report.result)
        db.add(log)

    notification = Notification(
        user_id=user.id,
        message=f"Device {report.device_id} reported {report.status} for command {command.id}",
        is_read=0,
    )
    db.add(notification)
    db.commit()
    db.refresh(command)
    record_outcome(db, command, report.status)

    device = db.query(Device).filter(Device.id == report.device_id).first()
    if device:
        device.last_seen = datetime.utcnow()
        db.commit()

    return {"status": "updated", "command_id": command.id, "task_status": task_execution.status}
