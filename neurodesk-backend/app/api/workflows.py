from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Workflow, WorkflowStep, Device, Command, Notification
from app.schemas.master_schemas import WorkflowCreate
from app.websocket.manager import manager
import json

router = APIRouter(prefix="/workflows", tags=["Workflows"])

@router.post("/create")
def create_workflow(wf: WorkflowCreate, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    if wf.device_id:
        device = db.query(Device).filter(Device.id == wf.device_id, Device.user_id == user.id).first()
        if not device:
            raise HTTPException(status_code=404, detail="Device not found or not owned by user")

    workflow = Workflow(user_id=user.id, device_id=wf.device_id, name=wf.name, description=wf.description or "")
    db.add(workflow)
    db.commit()
    db.refresh(workflow)

    for index, step in enumerate(wf.steps, start=1):
        action_text = step.get("action") if isinstance(step, dict) else str(step)
        step_record = WorkflowStep(workflow_id=workflow.id, step_order=index, action=action_text)
        db.add(step_record)

    db.commit()

    notification = Notification(user_id=user.id, message=f"Workflow '{workflow.name}' created", is_read=0)
    db.add(notification)
    db.commit()

    return {"status": "created", "workflow_id": workflow.id}

@router.post("/run")
async def run_workflow(workflow_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    workflow = db.query(Workflow).filter(Workflow.id == workflow_id, Workflow.user_id == user.id).first()
    if not workflow:
        raise HTTPException(status_code=404, detail="Workflow not found")

    steps = db.query(WorkflowStep).filter(WorkflowStep.workflow_id == workflow.id).order_by(WorkflowStep.step_order).all()
    if not steps:
        raise HTTPException(status_code=400, detail="Workflow contains no steps")

    for step in steps:
        command = Command(
            user_id=user.id,
            device_id=workflow.device_id if workflow.device_id else 0,
            command=step.action,
            status="pending"
        )
        db.add(command)
    db.commit()

    if workflow.device_id:
        await manager.send_personal_message(
            json.dumps({
                "event": "workflow_run",
                "workflow_id": workflow.id,
                "status": "started"
            }),
            workflow.device_id
        )

    notification = Notification(user_id=user.id, message=f"Workflow '{workflow.name}' started", is_read=0)
    db.add(notification)
    db.commit()

    return {"status": "running", "workflow_id": workflow.id}
