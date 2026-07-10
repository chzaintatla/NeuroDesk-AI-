from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, EmailLog, Notification
from app.schemas.master_schemas import EmailSend

router = APIRouter(prefix="/email", tags=["Email"])

@router.post("/send")
def send_email(email: EmailSend, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    log = EmailLog(user_id=user.id, subject=email.subject)
    db.add(log)
    notification = Notification(user_id=user.id, message=f"Email queued to {email.to_email}", is_read=0)
    db.add(notification)
    db.commit()
    return {"status": "sent", "to": email.to_email}

@router.get("/history")
def email_history(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    emails = db.query(EmailLog).filter(EmailLog.user_id == user.id).order_by(EmailLog.id.desc()).all()
    return {"emails": [{"id": email.id, "subject": email.subject} for email in emails]}
