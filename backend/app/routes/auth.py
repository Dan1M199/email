from fastapi import APIRouter, HTTPException, status

from ..schemas import AppleSignIn, DevSignIn, TokenOut
from ..security import AppSettings, DBSession, dev_code_matches, issue_token, sign_in_owner, verify_apple_identity_token

router = APIRouter(prefix="/v1/auth", tags=["auth"])


@router.post("/apple", response_model=TokenOut)
async def sign_in_with_apple(body: AppleSignIn, session: DBSession, settings: AppSettings) -> TokenOut:
    apple_sub = verify_apple_identity_token(body.identity_token, settings)
    user = await sign_in_owner(session, apple_sub, settings)
    token, expires = issue_token(user.id, settings)
    return TokenOut(token=token, expires_at=expires)


@router.post("/dev", response_model=TokenOut)
async def dev_sign_in(body: DevSignIn, session: DBSession, settings: AppSettings) -> TokenOut:
    """Development only (APP_ENV=dev and DEV_LOGIN_CODE set): signs in as the server's owner."""
    if not dev_code_matches(body.code, settings):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Developer sign-in is off or the code is wrong")
    user = await sign_in_owner(session, None, settings)
    token, expires = issue_token(user.id, settings)
    return TokenOut(token=token, expires_at=expires)
