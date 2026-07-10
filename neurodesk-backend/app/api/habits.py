from datetime import datetime
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import Habit, User, Command
from app.schemas.master_schemas import HabitCreate, HabitOut

router = APIRouter(prefix="/habits", tags=["Habits"])

@router.post("/", response_model=HabitOut)
def add_habit(habit_in: HabitCreate, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    existing = db.query(Habit).filter(Habit.user_id == user.id, Habit.habit == habit_in.habit).first()
    if existing:
        existing.frequency += habit_in.frequency or 1
        existing.last_used = datetime.utcnow()
        db.commit()
        db.refresh(existing)
        return existing

    habit = Habit(
        user_id=user.id,
        habit=habit_in.habit,
        frequency=habit_in.frequency or 1,
        last_used=datetime.utcnow()
    )
    db.add(habit)
    db.commit()
    db.refresh(habit)
    return habit

@router.get("/", response_model=list[HabitOut])
def list_habits(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return db.query(Habit).filter(Habit.user_id == user.id).order_by(Habit.frequency.desc()).all()

@router.get("/summary")
def habit_summary(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    habits = db.query(Habit).filter(Habit.user_id == user.id).order_by(Habit.frequency.desc()).limit(5).all()
    return {"top_habits": [{"habit": h.habit, "frequency": h.frequency} for h in habits]}
