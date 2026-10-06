from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Workflow, WorkflowStep, Device, Notification
from app.schemas.master_schemas import WorkflowCreate
from app.agents.langchain_agent import run_agent_loop
from app.services.dispatch_service import create_and_dispatch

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
    if not workflow.device_id:
        raise HTTPException(status_code=400, detail="Workflow has no target device to run on")
    device = db.query(Device).filter(Device.id == workflow.device_id, Device.user_id == user.id).first()
    if not device:
        raise HTTPException(status_code=404, detail="Workflow's target device not found or not owned by user")

    steps = db.query(WorkflowStep).filter(WorkflowStep.workflow_id == workflow.id).order_by(WorkflowStep.step_order).all()
    if not steps:
        raise HTTPException(status_code=400, detail="Workflow contains no steps")

    # Each step is free text the user typed when building the workflow (e.g.
    # "Open Chrome"), so it goes through the same AI Brain -> Permission
    # Engine pipeline a typed chat command would — one command_id per step,
    # each independently risk-scored and dispatched (or held for approval).
    results = []
    for step in steps:
        result = run_agent_loop(db, user.id, step.action)
        if result["type"] == "clarification":
            results.append({"step": step.step_order, "action": step.action, "status": "skipped_ambiguous",
                             "options": result["options"]})
            continue
        command = await create_and_dispatch(db, user, workflow.device_id, step.action, result["plan"])
        results.append({"step": step.step_order, "action": step.action, "command_id": command.id, "status": command.status})

    notification = Notification(user_id=user.id, message=f"Workflow '{workflow.name}' started", is_read=0)
    db.add(notification)
    db.commit()

    return {"status": "running", "workflow_id": workflow.id, "steps": results}
