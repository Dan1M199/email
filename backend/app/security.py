"""App sessions: Sign in with Apple (or the dev sign-in) → a short app JWT the phone keeps in its Keychain.

This is a personal server: the first user to sign in owns it, and nobody else can (SPEC A1).
"""

import hmac
import uuid
from datetime import datetime, timedelta, timezone
from functools import lru_cache
from typing import Annotated

import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from .config import Settings, get_settings
from .db import get_session
from .models import User

APPLE_ISSUER = "https://appleid.apple.com"
APPLE_KEYS_URL = "https://appleid.apple.com/auth/keys"
JWT_ALGORITHM = "HS256"
JWT_AUDIENCE = "mail-app"

_bearer = HTTPBearer(auto_error=False)


def issue_token(user_id: uuid.UUID, settings: Settings) -> tuple[str, datetime]:
    expires = datetime.now(timezone.utc) + timedelta(days=settings.jwt_ttl_days)
    token = jwt.encode(
        {"sub": str(user_id), "aud": JWT_AUDIENCE, "exp": expires, "iat": datetime.now(timezone.utc)},
        settings.jwt_secret,
        algorithm=JWT_ALGORITHM,
    )
    return token, expires


@lru_cache
def _apple_keys() -> jwt.PyJWKClient:
    return jwt.PyJWKClient(APPLE_KEYS_URL, cache_keys=True)


def verify_apple_identity_token(identity_token: str, settings: Settings) -> str:
    """Returns Apple's stable user ID (`sub`) for a valid identity token from this app."""
    try:
        key = _apple_keys().get_signing_key_from_jwt(identity_token)
        claims = jwt.decode(
            identity_token,
            key.key,
            algorithms=["RS256"],
            audience=settings.apple_bundle_id,
            issuer=APPLE_ISSUER,
        )
    except jwt.PyJWTError as error:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Apple sign-in couldn't be verified") from error
    return str(claims["sub"])


def dev_code_matches(code: str, settings: Settings) -> bool:
    return (
        settings.is_dev
        and bool(settings.dev_login_code)
        and hmac.compare_digest(code.encode(), settings.dev_login_code.encode())
    )


async def owner(session: AsyncSession) -> User | None:
    return (await session.execute(select(User).order_by(User.created_at).limit(1))).scalar_one_or_none()


async def sign_in_owner(session: AsyncSession, apple_sub: str | None, settings: Settings) -> User:
    """Finds or creates the server's one user.

    Dev sign-in (`apple_sub` None) signs in as the owner. Apple sign-in binds to the owner the first time,
    and after that must match.
    """
    allowed = {sub.strip() for sub in settings.allowed_apple_subs.split(",") if sub.strip()}
    if apple_sub is not None and allowed and apple_sub not in allowed:
        raise HTTPException(status.HTTP_403_FORBIDDEN, "This Apple ID isn't allowed on this server")

    user = await owner(session)
    if user is None:
        user = User(apple_sub=apple_sub)
        session.add(user)
    elif apple_sub is not None:
        if user.apple_sub is None:
            user.apple_sub = apple_sub
        elif user.apple_sub != apple_sub:
            raise HTTPException(status.HTTP_403_FORBIDDEN, "This server belongs to another Apple ID")
    await session.commit()
    return user


async def current_user(
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(_bearer)],
    session: Annotated[AsyncSession, Depends(get_session)],
    settings: Annotated[Settings, Depends(get_settings)],
) -> User:
    if credentials is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Sign in first")
    try:
        claims = jwt.decode(
            credentials.credentials, settings.jwt_secret, algorithms=[JWT_ALGORITHM], audience=JWT_AUDIENCE
        )
        user_id = uuid.UUID(claims["sub"])
    except (jwt.PyJWTError, KeyError, ValueError) as error:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Session expired") from error
    user = await session.get(User, user_id)
    if user is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Session expired")
    return user


CurrentUser = Annotated[User, Depends(current_user)]
DBSession = Annotated[AsyncSession, Depends(get_session)]
AppSettings = Annotated[Settings, Depends(get_settings)]
