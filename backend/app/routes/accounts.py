"""Accounts: connecting Gmail and Outlook (OAuth hand-off) and iCloud (app-specific password), folders,
nicknames and disconnecting.

Gmail and Outlook: the app opens `auth_url` in ASWebAuthenticationSession; the provider redirects to
/oauth/{google,microsoft}/callback here; we exchange the code (the client secret stays on the server),
store the tokens in the vault, start the first sync, and redirect to `emaildan://oauth?...`, which
closes the sheet in the app. iCloud has no OAuth: the app sends the address and app-specific password
once; we check them against iCloud's IMAP server and keep the password encrypted.
"""

import asyncio
import logging
import secrets
import uuid
from collections.abc import Awaitable
from datetime import datetime, timedelta, timezone
from typing import Any, TypeVar
from urllib.parse import urlencode

from fastapi import APIRouter, HTTPException, Response, status
from fastapi.responses import RedirectResponse
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from .. import crypto, providers
from ..common import (
    FOLDER_ROLE_ORDER,
    PROVIDER_NAMES,
    FolderExists,
    FolderNotEmpty,
    FolderNotFound,
    ProviderError,
    ReauthRequired,
    http_client,
)
from ..config import Settings
from ..gmail import oauth as google_oauth
from ..gmail.client import FakeGmailClient
from ..gmail.oauth import TokenSet, new_pkce
from ..icloud import imap
from ..icloud.mailbox import forget as forget_icloud
from ..models import Account, OAuthState, ProviderToken
from ..outlook import oauth as microsoft_oauth
from ..outlook.graph import FakeGraphClient
from ..schemas import (
    AccountOut,
    AccountPatch,
    ConnectICloudIn,
    ConnectIn,
    ConnectOut,
    FolderIn,
    FolderOut,
    FolderRename,
    LabelOut,
)
from ..security import AppSettings, CurrentUser, DBSession

log = logging.getLogger(__name__)
router = APIRouter(tags=["accounts"])
T = TypeVar("T")
STATE_TTL = timedelta(minutes=10)
GMAIL_PROFILE_URL = "https://gmail.googleapis.com/gmail/v1/users/me/profile"
GRAPH_ME_URL = "https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName"
# Keeps first-sync tasks alive until they finish.
_background: set[asyncio.Task[None]] = set()


def start_sync(account_id: uuid.UUID, settings: Settings) -> None:
    task = asyncio.create_task(providers.sync_account(account_id, settings))
    _background.add(task)
    task.add_done_callback(_background.discard)


@router.get("/v1/accounts", response_model=list[AccountOut])
async def list_accounts(user: CurrentUser, session: DBSession) -> list[AccountOut]:
    rows = await session.execute(select(Account).where(Account.user_id == user.id).order_by(Account.created_at))
    return [AccountOut.of(account) for account in rows.scalars()]


async def _store_account(
    session: AsyncSession,
    user_id: uuid.UUID,
    provider: str,
    email: str,
    secret: str,
    tokens: TokenSet | None = None,
    sync_state: dict[str, Any] | None = None,
) -> Account:
    """Adds the account, or refreshes the credentials of the one already connected (signing in again)."""
    account = (
        await session.execute(
            select(Account).where(Account.user_id == user_id, Account.provider == provider, Account.email == email)
        )
    ).scalar_one_or_none()
    if account is None:
        account = Account(user_id=user_id, provider=provider, email=email)
        session.add(account)
        await session.flush()
    account.status = "ok"
    if sync_state is not None:
        account.sync_state = {**(account.sync_state or {}), **sync_state}
    token = await session.get(ProviderToken, account.id)
    if token is None:
        token = ProviderToken(account_id=account.id, refresh_token=b"")
        session.add(token)
    token.refresh_token = crypto.encrypt(secret) or b""
    token.access_token = crypto.encrypt(tokens.access_token) if tokens else None
    token.access_expires_at = tokens.expires_at if tokens else None
    token.scope = tokens.scope if tokens else "imap"
    await session.commit()
    return account


def _back_to_app(settings: Settings, **params: str) -> RedirectResponse:
    return RedirectResponse(f"{settings.app_callback_scheme}://oauth?{urlencode(params)}", status_code=302)


async def _begin_oauth(session: AsyncSession, user_id: uuid.UUID, provider: str) -> tuple[str, str]:
    """A fresh state + PKCE pair for one sign-in; old ones are cleared."""
    await session.execute(delete(OAuthState).where(OAuthState.created_at < datetime.now(timezone.utc) - STATE_TTL))
    state = secrets.token_urlsafe(32)
    verifier, challenge = new_pkce()
    session.add(OAuthState(state=state, user_id=user_id, provider=provider, code_verifier=verifier))
    await session.commit()
    return state, challenge


async def _finish_oauth(session: AsyncSession, provider: str, state: str) -> OAuthState | None:
    pending = await session.get(OAuthState, state) if state else None
    if pending is None or pending.provider != provider or pending.created_at < datetime.now(timezone.utc) - STATE_TTL:
        return None
    await session.delete(pending)
    await session.commit()
    return pending


def _fake_callback(settings: Settings, path: str, state: str, email: str) -> str:
    query = urlencode({"state": state, "code": f"fake:{email}"})
    return f"{settings.public_base_url.rstrip('/')}{path}?{query}"


# MARK: - Gmail


@router.post("/v1/accounts/gmail/connect", response_model=ConnectOut)
async def connect_gmail(body: ConnectIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> ConnectOut:
    fake = settings.fake("gmail")
    if not fake and not (settings.google_client_id and settings.google_client_secret):
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Google sign-in isn't set up on the server yet")
    state, challenge = await _begin_oauth(session, user.id, "gmail")
    if fake:
        url = _fake_callback(settings, "/oauth/google/callback", state, body.login_hint or "dan.fake@gmail.com")
    else:
        url = google_oauth.authorization_url(settings, state, challenge, body.login_hint)
    return ConnectOut(auth_url=url, callback_scheme=settings.app_callback_scheme)


@router.get("/oauth/google/callback", include_in_schema=False)
async def google_callback(
    session: DBSession, settings: AppSettings, state: str = "", code: str = "", error: str = ""
) -> RedirectResponse:
    pending = await _finish_oauth(session, "gmail", state)
    if pending is None:
        return _back_to_app(settings, status="error", message="That sign-in expired. Try again.")
    if error or not code:
        return _back_to_app(settings, status="cancelled" if error == "access_denied" else "error", message=error)

    try:
        if settings.fake("gmail") and code.startswith("fake:"):
            tokens = TokenSet("fake-access", datetime.now(timezone.utc) + timedelta(hours=1), "fake-refresh", "")
            email = code.removeprefix("fake:")
            FakeGmailClient.mailbox(email)
        else:
            tokens = await google_oauth.exchange_code(http_client(), settings, code, pending.code_verifier)
            if not tokens.refresh_token:
                return _back_to_app(settings, status="error", message="Google didn't grant offline access.")
            if "gmail.modify" not in tokens.scope:
                return _back_to_app(settings, status="error", message="Allow Gmail access to connect.")
            # Who is this? Ask Gmail with the new token.
            profile = await http_client().get(GMAIL_PROFILE_URL, headers={"Authorization": f"Bearer {tokens.access_token}"})
            profile.raise_for_status()
            email = profile.json()["emailAddress"]
    except Exception:  # noqa: BLE001 - report, never leak details to the browser
        log.exception("Google code exchange failed")
        return _back_to_app(settings, status="error", message="Google sign-in failed. Try again.")

    account = await _store_account(session, pending.user_id, "gmail", email, tokens.refresh_token or "", tokens)
    start_sync(account.id, settings)
    return _back_to_app(settings, status="ok", account=str(account.id))


# MARK: - Outlook


@router.post("/v1/accounts/outlook/connect", response_model=ConnectOut)
async def connect_outlook(body: ConnectIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> ConnectOut:
    fake = settings.fake("outlook")
    if not fake and not (settings.microsoft_client_id and settings.microsoft_client_secret):
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Microsoft sign-in isn't set up on the server yet")
    state, challenge = await _begin_oauth(session, user.id, "outlook")
    if fake:
        url = _fake_callback(settings, "/oauth/microsoft/callback", state, body.login_hint or "dan.fake@outlook.com")
    else:
        url = microsoft_oauth.authorization_url(settings, state, challenge, body.login_hint)
    return ConnectOut(auth_url=url, callback_scheme=settings.app_callback_scheme)


@router.get("/oauth/microsoft/callback", include_in_schema=False)
async def microsoft_callback(
    session: DBSession,
    settings: AppSettings,
    state: str = "",
    code: str = "",
    error: str = "",
    error_description: str = "",
) -> RedirectResponse:
    pending = await _finish_oauth(session, "outlook", state)
    if pending is None:
        return _back_to_app(settings, status="error", message="That sign-in expired. Try again.")
    if error or not code:
        if error == "access_denied":
            return _back_to_app(settings, status="cancelled")
        log.warning("Microsoft sign-in refused: %s %s", error, error_description[:200])
        return _back_to_app(settings, status="error", message="Microsoft sign-in failed. Try again.")

    try:
        if settings.fake("outlook") and code.startswith("fake:"):
            tokens = TokenSet("fake-access", datetime.now(timezone.utc) + timedelta(hours=1), "fake-refresh", "")
            email = code.removeprefix("fake:")
            FakeGraphClient.mailbox(email)
        else:
            tokens = await microsoft_oauth.exchange_code(http_client(), settings, code, pending.code_verifier)
            if not tokens.refresh_token:
                return _back_to_app(settings, status="error", message="Microsoft didn't grant offline access.")
            if "mail.readwrite" not in tokens.scope.lower():
                return _back_to_app(settings, status="error", message="Allow mail access to connect.")
            me = await http_client().get(GRAPH_ME_URL, headers={"Authorization": f"Bearer {tokens.access_token}"})
            me.raise_for_status()
            email = me.json().get("mail") or me.json()["userPrincipalName"]
    except Exception:  # noqa: BLE001 - report, never leak details to the browser
        log.exception("Microsoft code exchange failed")
        return _back_to_app(settings, status="error", message="Microsoft sign-in failed. Try again.")

    account = await _store_account(session, pending.user_id, "outlook", email.lower(), tokens.refresh_token or "", tokens)
    start_sync(account.id, settings)
    return _back_to_app(settings, status="ok", account=str(account.id))


# MARK: - iCloud


@router.post("/v1/accounts/icloud/connect", response_model=AccountOut)
async def connect_icloud(body: ConnectICloudIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> AccountOut:
    """Checks the app-specific password against iCloud's IMAP server, then keeps it in the vault and
    starts the first sync. 422 with a plain message when iCloud refuses it."""
    email = body.email.strip().lower()
    password = body.password.strip()
    try:
        if settings.fake("icloud"):
            server = imap.FakeImapServer.get(email)
            login = imap.login_names(email)[0]
            imap.FakeImap(server, login, password)
        else:
            login = await asyncio.to_thread(
                imap.find_login, settings.icloud_imap_host, settings.icloud_imap_port, email, password
            )
    except ReauthRequired as error:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_ENTITY,
            "iCloud didn't accept that password. Use an app-specific password, not your Apple Account password.",
        ) from error
    except Exception as error:  # noqa: BLE001 - network, TLS; never echo details
        log.warning("iCloud sign-in check failed: %s", type(error).__name__)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "Couldn't reach iCloud. Try again.") from error

    account = await _store_account(session, user.id, "icloud", email, password, sync_state={"login": login})
    forget_icloud(account.id)
    start_sync(account.id, settings)
    return AccountOut.of(account)


# MARK: - Account


async def _owned(session: DBSession, user: CurrentUser, account_id: uuid.UUID) -> Account:
    account = await session.get(Account, account_id)
    if account is None or account.user_id != user.id:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such account")
    return account


@router.patch("/v1/accounts/{account_id}", response_model=AccountOut)
async def update_account(account_id: uuid.UUID, body: AccountPatch, user: CurrentUser, session: DBSession) -> AccountOut:
    account = await _owned(session, user, account_id)
    account.nickname = (body.nickname or "").strip() or None
    await session.commit()
    return AccountOut.of(account)


@router.delete("/v1/accounts/{account_id}", status_code=status.HTTP_204_NO_CONTENT)
async def disconnect(account_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> Response:
    """Forgets the account and its cached mail here; nothing changes in the mailbox itself. Google's grant
    is revoked; Microsoft has no per-app revoke for personal accounts (remove it at
    account.live.com/consent/Manage); iCloud's app-specific password can be revoked at account.apple.com."""
    account = await _owned(session, user, account_id)
    token = await session.get(ProviderToken, account.id)
    if account.provider == "gmail" and token is not None and not settings.fake("gmail"):
        try:
            await google_oauth.revoke(http_client(), crypto.decrypt(token.refresh_token) or "")
        except Exception:  # noqa: BLE001 - forget it locally either way
            log.warning("revoke failed for a Gmail account")
    if account.provider == "icloud":
        forget_icloud(account.id)
    await session.delete(account)
    await session.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# MARK: - Folders


def _noun(account: Account) -> str:
    return "label" if account.provider == "gmail" else "folder"


async def _folder_call(account: Account, work: Awaitable[T]) -> T:
    try:
        return await work
    except ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except FolderNotFound as error:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such folder") from error
    except FolderExists as error:
        raise HTTPException(status.HTTP_409_CONFLICT, f"A {_noun(account)} with that name already exists") from error
    except FolderNotEmpty as error:
        raise HTTPException(
            status.HTTP_409_CONFLICT, "iCloud only deletes empty folders. Move its mail and folders out first."
        ) from error
    except ProviderError as error:
        log.warning("folder change failed: %s", error)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, f"{PROVIDER_NAMES[account.provider]} didn't accept the change") from error


def _editable(folder_id: str) -> None:
    if folder_id in FOLDER_ROLE_ORDER:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "System folders can't be changed")


def _name(account: Account, raw: str) -> str:
    name = raw.strip().strip("/")
    if not name:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, f"Name the {_noun(account)}")
    return name


@router.get("/v1/accounts/{account_id}/labels", response_model=list[LabelOut])
async def labels(account_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> list[LabelOut]:
    """Move destinations: Gmail labels, or Outlook and iCloud folders."""
    account = await _owned(session, user, account_id)
    return [LabelOut(**label) for label in await _folder_call(account, providers.user_labels(account, settings))]


@router.get("/v1/accounts/{account_id}/folders", response_model=list[FolderOut])
async def folders(account_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> list[FolderOut]:
    account = await _owned(session, user, account_id)
    return [FolderOut(**folder) for folder in await _folder_call(account, providers.account_folders(account, settings))]


@router.post("/v1/accounts/{account_id}/folders", response_model=list[FolderOut], status_code=status.HTTP_201_CREATED)
async def create_folder(
    account_id: uuid.UUID, body: FolderIn, user: CurrentUser, session: DBSession, settings: AppSettings
) -> list[FolderOut]:
    """Creates a label or folder (inside `parent_id` when given) and returns the account's folders."""
    account = await _owned(session, user, account_id)
    name = _name(account, body.name)
    if body.parent_id:
        _editable(body.parent_id)
    await _folder_call(account, providers.create_folder(account, name, body.parent_id, settings))
    return [FolderOut(**folder) for folder in await _folder_call(account, providers.account_folders(account, settings))]


@router.patch("/v1/accounts/{account_id}/folders/{folder_id}", response_model=list[FolderOut])
async def rename_folder(
    account_id: uuid.UUID, folder_id: str, body: FolderRename, user: CurrentUser, session: DBSession, settings: AppSettings
) -> list[FolderOut]:
    _editable(folder_id)
    account = await _owned(session, user, account_id)
    name = _name(account, body.name)
    await _folder_call(account, providers.rename_folder(account, folder_id, name, settings))
    return [FolderOut(**folder) for folder in await _folder_call(account, providers.account_folders(account, settings))]


@router.delete("/v1/accounts/{account_id}/folders/{folder_id}", response_model=list[FolderOut])
async def delete_folder(
    account_id: uuid.UUID, folder_id: str, user: CurrentUser, session: DBSession, settings: AppSettings
) -> list[FolderOut]:
    _editable(folder_id)
    account = await _owned(session, user, account_id)
    await _folder_call(account, providers.delete_folder(account, folder_id, settings))
    return [FolderOut(**folder) for folder in await _folder_call(account, providers.account_folders(account, settings))]
