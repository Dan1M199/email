import asyncio
import base64
import json
import logging
import uuid

import httpx
from fastapi import APIRouter, HTTPException, Query, Response, status
from sqlalchemy import select

from .. import providers
from ..common import (
    ATTACHMENT_LIMITS,
    FOLDER_ROLE_ORDER,
    PROVIDER_NAMES,
    Attachment,
    FolderNotFound,
    Outgoing,
    ProviderError,
    ReauthRequired,
    attachment_bytes,
)
from ..models import Account, Message
from ..schemas import (
    AccountOut,
    ActionIn,
    ActionOut,
    BodyOut,
    DraftIn,
    FolderPageOut,
    MessageOut,
    SendIn,
    SendOut,
    SyncOut,
)
from ..security import AppSettings, CurrentUser, DBSession

log = logging.getLogger(__name__)
router = APIRouter(prefix="/v1", tags=["mail"])
# Pull to refresh waits this long for the accounts to sync before answering anyway.
REFRESH_TIMEOUT = 20


@router.get("/sync", response_model=SyncOut)
async def changes(
    user: CurrentUser,
    session: DBSession,
    since: int = Query(0, ge=0),
    limit: int = Query(500, ge=1, le=2000),
) -> SyncOut:
    accounts = list(
        (await session.execute(select(Account).where(Account.user_id == user.id).order_by(Account.created_at))).scalars()
    )
    provider_of = {account.id: account.provider for account in accounts}
    rows = list(
        (
            await session.execute(
                select(Message)
                .where(Message.account_id.in_(provider_of.keys()), Message.change_seq > since)
                .order_by(Message.change_seq)
                .limit(limit + 1)
            )
        ).scalars()
    )
    has_more = len(rows) > limit
    rows = rows[:limit]
    visible = [MessageOut.of(message, provider_of[message.account_id]) for message in rows if message.is_visible]
    # A fresh install has nothing to remove.
    removed = [] if since == 0 else [message.id for message in rows if not message.is_visible]
    return SyncOut(
        cursor=rows[-1].change_seq if rows else since,
        has_more=has_more,
        accounts=[AccountOut.of(account) for account in accounts],
        messages=visible,
        removed=removed,
    )


@router.post("/sync/refresh", status_code=status.HTTP_204_NO_CONTENT)
async def refresh(user: CurrentUser, session: DBSession, settings: AppSettings) -> Response:
    """Pull to refresh: sync every account with its provider now, then the app calls /v1/sync."""
    account_ids = list(
        (
            await session.execute(select(Account.id).where(Account.user_id == user.id, Account.status == "ok"))
        ).scalars()
    )
    jobs = [asyncio.create_task(providers.sync_account(account_id, settings)) for account_id in account_ids]
    if jobs:
        done, _ = await asyncio.wait(jobs, timeout=REFRESH_TIMEOUT)
        for job in done:
            if job.exception():
                log.warning("refresh failed: %s", job.exception())
    return Response(status_code=status.HTTP_204_NO_CONTENT)


async def _message(session: DBSession, user: CurrentUser, message_id: uuid.UUID) -> tuple[Message, Account]:
    row = (
        await session.execute(
            select(Message, Account)
            .join(Account, Message.account_id == Account.id)
            .where(Message.id == message_id, Account.user_id == user.id)
        )
    ).first()
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such message")
    return row[0], row[1]


@router.get("/messages/{message_id}/body", response_model=BodyOut, response_model_exclude_unset=True)
async def body(message_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> BodyOut:
    message, account = await _message(session, user, message_id)
    try:
        result = await providers.message_body(session, message, account, settings)
    except ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except (ProviderError, httpx.HTTPError) as error:
        log.warning("body download failed: %s", error)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "The email didn't download") from error
    output = BodyOut(html=result.html, text=result.text)
    if result.authentication:
        output.authentication = result.authentication
    return output


@router.post("/messages/actions", response_model=ActionOut)
async def action(body: ActionIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> ActionOut:
    if body.op == "snooze" and body.until is None:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "Snooze needs `until`")
    if body.op in ("move", "unmove") and not body.label_id:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "Move needs `label_id`")
    try:
        updated = await providers.apply_action(
            session, user.id, body.op, body.ids, settings, body.until, body.label_id, body.from_label_id
        )
    except ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except (ProviderError, httpx.HTTPError) as error:
        log.warning("action %s failed: %s", body.op, error)
        service = error.service if isinstance(error, ProviderError) else "Your mail provider"
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, f"{service} didn't accept the change") from error
    rows = await session.execute(select(Account.id, Account.provider).where(Account.user_id == user.id))
    provider_of = dict(rows.all())
    return ActionOut(messages=[MessageOut.of(message, provider_of[message.account_id]) for message in updated])


ROLES = set(FOLDER_ROLE_ORDER)


def _decode_cursor(cursor: str | None) -> dict[str, str] | None:
    if not cursor:
        return None
    try:
        data = json.loads(base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4)))
        return {str(key): str(value) for key, value in data.items()}
    except (ValueError, AttributeError) as error:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "Bad cursor") from error


def _encode_cursor(tokens: dict[str, str]) -> str | None:
    if not tokens:
        return None
    return base64.urlsafe_b64encode(json.dumps(tokens).encode()).decode().rstrip("=")


@router.get("/folders/{folder}/messages", response_model=FolderPageOut)
async def folder_messages(
    folder: str,
    user: CurrentUser,
    session: DBSession,
    settings: AppSettings,
    account_id: uuid.UUID | None = None,
    cursor: str | None = None,
    limit: int = Query(30, ge=1, le=100),
) -> FolderPageOut:
    """One page of a folder for one account, or of a role (Sent, Trash…) across every account
    (All mail). Pages from several accounts are merged newest first."""
    if account_id is None and folder not in ROLES:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "A label needs `account_id`")
    query = select(Account).where(Account.user_id == user.id, Account.status == "ok")
    if account_id is not None:
        query = query.where(Account.id == account_id)
    accounts = {str(account.id): account for account in (await session.execute(query)).scalars()}
    if account_id is not None and not accounts:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such account")

    tokens = _decode_cursor(cursor)
    pending = {key: "" for key in accounts} if tokens is None else {k: v for k, v in tokens.items() if k in accounts}
    per_account = max(limit // max(len(pending), 1), 10)

    async def one(key: str, token: str) -> tuple[str, list[Message], str | None]:
        rows, next_token = await providers.folder_page(accounts[key], folder, token or None, per_account, settings)
        return key, rows, next_token

    try:
        results = await asyncio.gather(*(one(key, token) for key, token in pending.items()))
    except ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except FolderNotFound as error:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such folder") from error
    except (ProviderError, httpx.HTTPError) as error:
        log.warning("folder %s failed: %s", folder, error)
        service = error.service if isinstance(error, ProviderError) else "Your mail provider"
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, f"{service} didn't send the folder") from error

    messages = [MessageOut.of(row, accounts[key].provider) for key, rows, _ in results for row in rows]
    messages.sort(key=lambda message: message.received_at, reverse=True)
    next_tokens = {key: token for key, _, token in results if token}
    return FolderPageOut(messages=messages, cursor=_encode_cursor(next_tokens))


@router.post("/messages/send", response_model=SendOut)
async def send(body: SendIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> SendOut:
    account = await session.get(Account, body.account_id)
    if account is None or account.user_id != user.id:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such account")
    reply_to = (await _message(session, user, body.reply_to_id))[0] if body.reply_to_id else None
    outgoing = outgoing_from(body, reply_to)
    try:
        sent_id = await providers.send(account, outgoing, settings)
    except ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except (ProviderError, httpx.HTTPError) as error:
        log.warning("send failed: %s", error)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, send_failure(account.provider, outgoing, error)) from error
    if body.draft_id:
        try:
            await providers.delete_draft(account, body.draft_id, settings)
        except Exception as error:  # noqa: BLE001 - it went out; a leftover draft is the lesser problem
            log.warning("couldn't remove the sent draft: %s", error)
    return SendOut(id=sent_id)


def outgoing_from(body: SendIn | DraftIn, reply_to: Message | None) -> Outgoing:
    try:
        attachments = [
            Attachment(item.filename, item.content_type, base64.b64decode(item.data, validate=True), item.content_id)
            for item in body.attachments
        ]
    except ValueError as error:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "An attachment isn't valid base64") from error
    return Outgoing(
        to=body.to, cc=body.cc, bcc=body.bcc, subject=body.subject, text=body.body, html=body.html,
        attachments=attachments, reply_to=reply_to,
    )


def send_failure(provider: str, outgoing: Outgoing, error: Exception) -> str:
    """The toast's words: name the size limit when the attachments are over it, else the provider."""
    name = PROVIDER_NAMES[provider]
    limit = ATTACHMENT_LIMITS[provider]
    if attachment_bytes(outgoing) > limit:
        return f"{name} takes up to {limit // (1024 * 1024)} MB of attachments"
    return f"{name} didn't send it"
