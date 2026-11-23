from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import TaskExecution, Command, User
from app.schemas.master_schemas import TaskExecutionOut

router = APIRouter(prefix="/task-executions", tags=["Task Executions"])


@router.get("/", response_model=list[TaskExecutionOut])
def list_task_executions(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return (
        db.query(TaskExecution)
        .join(Command)
        .filter(Command.user_id == user.id)
        .order_by(TaskExecution.started_at.desc())
        .all()
    )


@router.get("/{id}", response_model=TaskExecutionOut)
def get_task_execution(id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    execution = db.query(TaskExecution).join(Command).filter(TaskExecution.id == id, Command.user_id == user.id).first()
    if not execution:
        raise HTTPException(status_code=404, detail="Task execution not found")
    return execution
