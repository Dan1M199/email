import asyncio
import logging
import uuid

import httpx
from fastapi import APIRouter, HTTPException, Query, Response, status
from sqlalchemy import select

from ..gmail import oauth, sync
from ..gmail.client import GmailError
from ..models import Account, Message
from ..schemas import AccountOut, ActionIn, ActionOut, BodyOut, MessageOut, SendIn, SendOut, SyncOut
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
    providers = {account.id: account.provider for account in accounts}
    rows = list(
        (
            await session.execute(
                select(Message)
                .where(Message.account_id.in_(providers.keys()), Message.change_seq > since)
                .order_by(Message.change_seq)
                .limit(limit + 1)
            )
        ).scalars()
    )
    has_more = len(rows) > limit
    rows = rows[:limit]
    visible = [MessageOut.of(message, providers[message.account_id]) for message in rows if message.is_visible]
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
    jobs = [asyncio.create_task(sync.sync_account(account_id, settings)) for account_id in account_ids]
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


@router.get("/messages/{message_id}/body", response_model=BodyOut)
async def body(message_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings) -> BodyOut:
    message, account = await _message(session, user, message_id)
    try:
        result = await sync.message_body(session, message, account, settings)
    except oauth.ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except (GmailError, httpx.HTTPError) as error:
        log.warning("body download failed: %s", error)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "The email didn't download") from error
    return BodyOut(html=result.html, text=result.text)


@router.post("/messages/actions", response_model=ActionOut)
async def action(body: ActionIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> ActionOut:
    if body.op == "snooze" and body.until is None:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "Snooze needs `until`")
    if body.op in ("move", "unmove") and not body.label_id:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, "Move needs `label_id`")
    try:
        updated = await sync.apply_action(session, user.id, body.op, body.ids, settings, body.until, body.label_id)
    except oauth.ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except (GmailError, httpx.HTTPError) as error:
        log.warning("action %s failed: %s", body.op, error)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "Gmail didn't accept the change") from error
    rows = await session.execute(select(Account.id, Account.provider).where(Account.user_id == user.id))
    providers = dict(rows.all())
    return ActionOut(messages=[MessageOut.of(message, providers[message.account_id]) for message in updated])


@router.post("/messages/send", response_model=SendOut)
async def send(body: SendIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> SendOut:
    account = await session.get(Account, body.account_id)
    if account is None or account.user_id != user.id:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such account")
    reply_to = (await _message(session, user, body.reply_to_id))[0] if body.reply_to_id else None
    try:
        sent_id = await sync.send(account, body.to, body.cc, body.subject, body.body, reply_to, settings)
    except oauth.ReauthRequired as error:
        raise HTTPException(status.HTTP_409_CONFLICT, "needs_reauth") from error
    except (GmailError, httpx.HTTPError) as error:
        log.warning("send failed: %s", error)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "Gmail didn't send it") from error
    return SendOut(id=sent_id)
