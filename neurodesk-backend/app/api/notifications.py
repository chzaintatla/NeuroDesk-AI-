from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.api.deps import get_current_user, get_db
from app.database.models import User, Notification
from app.schemas.master_schemas import NotificationOut

router = APIRouter(prefix="/notifications", tags=["Notifications"])


@router.get("/", response_model=list[NotificationOut])
def get_notifications(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    return db.query(Notification).filter(Notification.user_id == user.id).order_by(Notification.id.desc()).all()


@router.put("/read")
def mark_as_read(notification_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    notification = (
        db.query(Notification).filter(Notification.id == notification_id, Notification.user_id == user.id).first()
    )
    if not notification:
        raise HTTPException(status_code=404, detail="Notification not found")
    notification.is_read = 1
    db.commit()
    return {"status": "updated"}


@router.put("/read-all")
def mark_all_as_read(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    db.query(Notification).filter(
        Notification.user_id == user.id, (Notification.is_read == 0) | (Notification.is_read == None)
    ).update({"is_read": 1}, synchronize_session=False)  # noqa: E711
    db.commit()
    return {"status": "updated"}


@router.put("/unread")
def mark_as_unread(notification_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    notification = (
        db.query(Notification).filter(Notification.id == notification_id, Notification.user_id == user.id).first()
    )
    if not notification:
        raise HTTPException(status_code=404, detail="Notification not found")
    notification.is_read = 0
    db.commit()
    return {"status": "updated"}


@router.delete("/{notification_id}")
def delete_notification(notification_id: int, user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    deleted = (
        db.query(Notification)
        .filter(Notification.id == notification_id, Notification.user_id == user.id)
        .delete(synchronize_session=False)
    )
    db.commit()
    if not deleted:
        raise HTTPException(status_code=404, detail="Notification not found")
    return {"status": "deleted"}


@router.delete("/")
def clear_notifications(user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    db.query(Notification).filter(Notification.user_id == user.id).delete(synchronize_session=False)
    db.commit()
    return {"status": "deleted"}
