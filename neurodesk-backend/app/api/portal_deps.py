"""Role checks for the web portal. The role is read from the database (or ADMIN_EMAILS) on every request;
hiding a menu in the browser is only cosmetic."""

from fastapi import Depends, HTTPException

from app.api.deps import get_current_user
from app.database.models import User
from app.services import portal_service as ps
from app.services.portal_service import ADMIN_ROLES, STAFF_ROLES, role_of


def require_staff(user: User = Depends(get_current_user)) -> User:
    """Support agents, administrators, super administrators."""
    if role_of(user) not in STAFF_ROLES:
        raise HTTPException(status_code=403, detail="You do not have access to this area.")
    return user


def require_admin(user: User = Depends(get_current_user)) -> User:
    if role_of(user) not in ADMIN_ROLES:
        raise HTTPException(status_code=403, detail="Administrator access is required.")
    return user


def require_super(user: User = Depends(get_current_user)) -> User:
    if role_of(user) != "superadmin":
        raise HTTPException(status_code=403, detail="Super administrator access is required.")
    return user


def perm(name: str):
    """Dependency factory: the caller's role must carry the named permission (see PERMISSIONS in portal_service).
    Checked on the server for every request, whatever the browser shows."""

    def check(user: User = Depends(get_current_user)) -> User:
        if not ps.has_perm(user, name):
            raise HTTPException(status_code=403, detail="You do not have permission for this action.")
        return user

    check.__name__ = f"perm_{name.replace('.', '_')}"
    return check
