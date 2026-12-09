"""Accounts and the Gmail OAuth hand-off.

The app opens `auth_url` in ASWebAuthenticationSession; Google redirects to /oauth/google/callback here;
we exchange the code (client secret stays on the server), store the tokens in the vault, start the first
sync, and redirect to `emaildan://oauth?...`, which closes the sheet in the app.
"""

import asyncio
import logging
import secrets
import uuid
from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode

from fastapi import APIRouter, HTTPException, Response, status
from fastapi.responses import RedirectResponse
from sqlalchemy import delete, select

from .. import crypto
from ..config import Settings
from ..gmail import oauth
from ..gmail.client import FakeGmailClient
from ..gmail.sync import http_client, sync_account, user_labels
from ..models import Account, OAuthState, ProviderToken
from ..schemas import AccountOut, ConnectIn, ConnectOut, LabelOut
from ..security import AppSettings, CurrentUser, DBSession

log = logging.getLogger(__name__)
router = APIRouter(tags=["accounts"])
STATE_TTL = timedelta(minutes=10)
PROFILE_URL = "https://gmail.googleapis.com/gmail/v1/users/me/profile"
# Keeps first-sync tasks alive until they finish.
_background: set[asyncio.Task[None]] = set()


def start_sync(account_id: uuid.UUID, settings: Settings) -> None:
    task = asyncio.create_task(sync_account(account_id, settings))
    _background.add(task)
    task.add_done_callback(_background.discard)


@router.get("/v1/accounts", response_model=list[AccountOut])
async def list_accounts(user: CurrentUser, session: DBSession) -> list[AccountOut]:
    rows = await session.execute(select(Account).where(Account.user_id == user.id).order_by(Account.created_at))
    return [AccountOut.of(account) for account in rows.scalars()]


@router.post("/v1/accounts/gmail/connect", response_model=ConnectOut)
async def connect_gmail(body: ConnectIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> ConnectOut:
    fake = settings.gmail_client == "fake" and settings.is_dev
    if not fake and not (settings.google_client_id and settings.google_client_secret):
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Google sign-in isn't set up on the server yet")
    await session.execute(delete(OAuthState).where(OAuthState.created_at < datetime.now(timezone.utc) - STATE_TTL))
    state = secrets.token_urlsafe(32)
    verifier, challenge = oauth.new_pkce()
    session.add(OAuthState(state=state, user_id=user.id, provider="gmail", code_verifier=verifier))
    await session.commit()
    if fake:
        query = urlencode({"state": state, "code": f"fake:{body.login_hint or 'dan.fake@gmail.com'}"})
        url = f"{settings.public_base_url.rstrip('/')}/oauth/google/callback?{query}"
    else:
        url = oauth.authorization_url(settings, state, challenge, body.login_hint)
    return ConnectOut(auth_url=url, callback_scheme=settings.app_callback_scheme)


def _back_to_app(settings: Settings, **params: str) -> RedirectResponse:
    return RedirectResponse(f"{settings.app_callback_scheme}://oauth?{urlencode(params)}", status_code=302)


@router.get("/oauth/google/callback", include_in_schema=False)
async def google_callback(
    session: DBSession,
    settings: AppSettings,
    state: str = "",
    code: str = "",
    error: str = "",
) -> RedirectResponse:
    pending = await session.get(OAuthState, state) if state else None
    if pending is None or pending.created_at < datetime.now(timezone.utc) - STATE_TTL:
        return _back_to_app(settings, status="error", message="That sign-in expired. Try again.")
    await session.delete(pending)
    await session.commit()
    if error or not code:
        return _back_to_app(settings, status="cancelled" if error == "access_denied" else "error", message=error)

    fake = settings.gmail_client == "fake" and settings.is_dev and code.startswith("fake:")
    try:
        if fake:
            tokens = oauth.TokenSet("fake-access", datetime.now(timezone.utc) + timedelta(hours=1), "fake-refresh", "")
            email = code.removeprefix("fake:")
            FakeGmailClient.mailbox(email)
        else:
            tokens = await oauth.exchange_code(http_client(), settings, code, pending.code_verifier)
            if not tokens.refresh_token:
                return _back_to_app(settings, status="error", message="Google didn't grant offline access.")
            if "gmail.modify" not in tokens.scope:
                return _back_to_app(settings, status="error", message="Allow Gmail access to connect.")
            # Who is this? Ask Gmail with the new token.
            profile = await http_client().get(
                PROFILE_URL, headers={"Authorization": f"Bearer {tokens.access_token}"}
            )
            profile.raise_for_status()
            email = profile.json()["emailAddress"]
    except Exception:  # noqa: BLE001 - report, never leak details to the browser
        log.exception("Google code exchange failed")
        return _back_to_app(settings, status="error", message="Google sign-in failed. Try again.")

    account = (
        await session.execute(
            select(Account).where(Account.user_id == pending.user_id, Account.provider == "gmail", Account.email == email)
        )
    ).scalar_one_or_none()
    if account is None:
        account = Account(user_id=pending.user_id, provider="gmail", email=email)
        session.add(account)
        await session.flush()
    account.status = "ok"
    token = await session.get(ProviderToken, account.id)
    if token is None:
        token = ProviderToken(account_id=account.id, refresh_token=b"")
        session.add(token)
    token.refresh_token = crypto.encrypt(tokens.refresh_token) or b""
    token.access_token = crypto.encrypt(tokens.access_token)
    token.access_expires_at = tokens.expires_at
    token.scope = tokens.scope
    await session.commit()

    start_sync(account.id, settings)
    return _back_to_app(settings, status="ok", account=str(account.id))


async def _owned(session: DBSession, user: CurrentUser, account_id: uuid.UUID) -> Account:
    account = await session.get(Account, account_id)
    if account is None or account.user_id != user.id:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such account")
    return account


@router.get("/v1/accounts/{account_id}/labels", response_model=list[LabelOut])
async def labels(account_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> list[LabelOut]:
    account = await _owned(session, user, account_id)
    try:
        return [LabelOut(**label) for label in await user_labels(account, settings)]
    except oauth.ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error


@router.delete("/v1/accounts/{account_id}", status_code=status.HTTP_204_NO_CONTENT)
async def disconnect(account_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> Response:
    """Revokes Google's grant and forgets the account and its cached mail (nothing changes in Gmail)."""
    account = await _owned(session, user, account_id)
    token = await session.get(ProviderToken, account.id)
    if token is not None and not (settings.gmail_client == "fake" and settings.is_dev):
        try:
            await oauth.revoke(http_client(), crypto.decrypt(token.refresh_token) or "")
        except Exception:  # noqa: BLE001 - forget it locally either way
            log.warning("revoke failed for %s", account.email)
    await session.delete(account)
    await session.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)

