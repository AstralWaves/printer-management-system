import time
from dataclasses import dataclass

from fastapi import Depends, HTTPException, Request, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from .config import SESSION_COOKIE_NAME
from .db import get_db
from .models import LoginSession, User
from .security import token_digest


@dataclass
class AuthContext:
    user: User
    session: LoginSession


def get_auth_context(
    request: Request, db: Session = Depends(get_db)
) -> AuthContext:
    token = request.cookies.get(SESSION_COOKIE_NAME)
    if not token:
        authorization = request.headers.get("authorization", "")
        if authorization.lower().startswith("bearer "):
            token = authorization[7:].strip()
    if not token:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Authentication required.")

    session = db.scalar(
        select(LoginSession).where(LoginSession.token_hash == token_digest(token))
    )
    now = int(time.time())
    if not session or session.revoked_at is not None or session.expires_at <= now:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Session is invalid or expired.")

    user = db.get(User, session.user_id)
    if not user or not user.active:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Account is disabled.")

    if request.method not in {"GET", "HEAD", "OPTIONS"}:
        csrf = request.headers.get("x-csrf-token")
        if not csrf or csrf != session.csrf_token:
            raise HTTPException(status.HTTP_403_FORBIDDEN, "CSRF token is missing or invalid.")

    return AuthContext(user=user, session=session)


def require_admin(context: AuthContext = Depends(get_auth_context)) -> AuthContext:
    if context.user.role != "admin":
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Administrator role required.")
    return context
