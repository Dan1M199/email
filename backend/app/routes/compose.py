"""Compose (SPEC C7): provider drafts, recipient suggestions and Write with AI."""

import json
import logging
import math
import uuid
from collections.abc import AsyncIterator
from datetime import datetime, timedelta, timezone

import httpx
from fastapi import APIRouter, HTTPException, Query, Response, status
from fastapi.responses import StreamingResponse
from sqlalchemy import select

from .. import crypto, providers
from ..common import PROVIDER_NAMES, ProviderError, ReauthRequired
from ..ai_budget import BudgetReached
from ..compose_ai import AINotConfigured, DraftRequest, stream_draft
from ..models import Account, Message
from ..schemas import ComposeDraftIn, ContactOut, DraftIn, DraftOut
from ..security import AppSettings, CurrentUser, DBSession
from .messages import _message, outgoing_from

log = logging.getLogger(__name__)
router = APIRouter(prefix="/v1", tags=["compose"])

# Recent correspondents: mail from the last year, each message's weight halving every 30 days. Someone you
# wrote to counts three times as much as someone who wrote to you.
CONTACT_WINDOW_DAYS = 365
CONTACT_HALF_LIFE_DAYS = 30
SENT_WEIGHT = 3.0
RECEIVED_WEIGHT = 1.0
CONTACT_SCAN = 5000
# Addresses nobody writes back to.
ROBOT_MARKERS = ("noreply", "no-reply", "donotreply", "do-not-reply", "notifications@", "mailer-daemon", "bounce")


async def _account(session: DBSession, user: CurrentUser, account_id: uuid.UUID) -> Account:
    account = await session.get(Account, account_id)
    if account is None or account.user_id != user.id:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No such account")
    return account


def _provider_error(account: Account, error: Exception, verb: str) -> HTTPException:
    if isinstance(error, ReauthRequired):
        return HTTPException(status.HTTP_409_CONFLICT, "needs_reauth")
    log.warning("%s failed: %s", verb, error)
    return HTTPException(status.HTTP_502_BAD_GATEWAY, f"{PROVIDER_NAMES[account.provider]} didn't {verb}")


# MARK: - Drafts


@router.put("/drafts", response_model=DraftOut)
async def save_draft(body: DraftIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> DraftOut:
    """Creates or replaces the draft in the account's Drafts folder. The returned ID may change (Outlook and
    iCloud file a new copy each time); send it back on the next save, on send, or to delete."""
    account = await _account(session, user, body.account_id)
    reply_to = (await _message(session, user, body.reply_to_id))[0] if body.reply_to_id else None
    try:
        draft_id = await providers.save_draft(account, outgoing_from(body, reply_to), body.draft_id, settings)
    except (ReauthRequired, ProviderError, httpx.HTTPError) as error:
        raise _provider_error(account, error, "save the draft") from error
    return DraftOut(draft_id=draft_id)


@router.delete("/drafts/{account_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_draft(
    account_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings, draft_id: str = Query(min_length=1)
) -> Response:
    account = await _account(session, user, account_id)
    try:
        await providers.delete_draft(account, draft_id, settings)
    except (ReauthRequired, ProviderError, httpx.HTTPError) as error:
        raise _provider_error(account, error, "remove the draft") from error
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# MARK: - Suggestions


@router.get("/contacts/recent", response_model=list[ContactOut])
async def recent_contacts(
    user: CurrentUser,
    session: DBSession,
    q: str = Query("", max_length=200),
    limit: int = Query(20, ge=1, le=100),
) -> list[ContactOut]:
    """People you email, ranked by how often and how recently (C7 suggestions). `q` matches the start of a
    name, any word of it, or the address."""
    accounts = list((await session.execute(select(Account).where(Account.user_id == user.id))).scalars())
    own = {account.email.lower() for account in accounts}
    if not accounts:
        return []
    now = datetime.now(timezone.utc)
    rows = (
        await session.execute(
            select(Message.from_name, Message.from_email, Message.to, Message.cc, Message.received_at)
            .where(
                Message.account_id.in_([account.id for account in accounts]),
                Message.received_at >= now - timedelta(days=CONTACT_WINDOW_DAYS),
            )
            .order_by(Message.received_at.desc())
            .limit(CONTACT_SCAN)
        )
    ).all()
    scores: dict[str, float] = {}
    names: dict[str, str] = {}

    def add(name: str, address: str, weight: float, when: datetime) -> None:
        address = address.strip().lower()
        if not address or "@" not in address or address in own or any(m in address for m in ROBOT_MARKERS):
            return
        if when.tzinfo is None:
            when = when.replace(tzinfo=timezone.utc)
        age = max((now - when).total_seconds() / 86400, 0)
        scores[address] = scores.get(address, 0) + weight * math.pow(0.5, age / CONTACT_HALF_LIFE_DAYS)
        if name and not names.get(address):
            names[address] = name.strip().strip('"')

    for from_name, from_email, to, cc, received_at in rows:
        if from_email.lower() in own:
            for item in (to or []) + (cc or []):
                add(item.get("name", ""), item.get("email", ""), SENT_WEIGHT, received_at)
        else:
            add(from_name, from_email, RECEIVED_WEIGHT, received_at)

    needle = q.strip().lower()

    def matches(address: str) -> bool:
        if not needle:
            return True
        name = names.get(address, "").lower()
        return address.startswith(needle) or name.startswith(needle) or any(w.startswith(needle) for w in name.split())

    ranked = sorted((a for a in scores if matches(a)), key=lambda a: -scores[a])[:limit]
    return [ContactOut(name=names.get(a, ""), email=a, score=round(scores[a], 4)) for a in ranked]


# MARK: - Write with AI


async def _own_name(session: DBSession, account: Account) -> str:
    """The owner's name as people address them: the To entry for this account in mail it received."""
    rows = (
        await session.execute(
            select(Message.to).where(Message.account_id == account.id).order_by(Message.received_at.desc()).limit(200)
        )
    ).scalars()
    for to in rows:
        for item in to or []:
            if item.get("email", "").lower() == account.email.lower() and item.get("name"):
                return item["name"].strip().strip('"')
    return ""


def _sse(event: str, data: dict) -> bytes:
    return f"event: {event}\ndata: {json.dumps(data)}\n\n".encode()


@router.post("/compose/draft")
async def compose_draft(body: ComposeDraftIn, user: CurrentUser, session: DBSession, settings: AppSettings) -> StreamingResponse:
    """Streams the draft as server-sent events: `delta` {"text"} pieces, then `done`, or `error` {"message"}.
    503 "ai_not_configured" until the backend has an Anthropic key."""
    account = await _account(session, user, body.from_account)
    thread: list[tuple[str, str, str]] = []
    if body.thread_message_ids:
        rows = (
            await session.execute(
                select(Message)
                .join(Account, Message.account_id == Account.id)
                .where(Message.id.in_(body.thread_message_ids), Account.user_id == user.id)
                .order_by(Message.received_at)
            )
        ).scalars()
        for message in rows:
            text = crypto.decrypt(message.body_text) or message.snippet
            sender = f"{message.from_name} <{message.from_email}>" if message.from_name else message.from_email
            thread.append((sender, message.received_at.strftime("%a, %b %d %Y %H:%M"), text))
    request = DraftRequest(
        prompt=body.prompt,
        tone=body.tone,
        sender_name=await _own_name(session, account),
        sender_email=account.email,
        recipients=body.recipients,
        subject=body.subject,
        existing_body=body.existing_body,
        thread=thread,
        refine=body.refine,
        previous_draft=body.previous_draft,
    )
    chunks = stream_draft(request, settings)
    # Pull the first piece before answering, so a missing key is a plain 503 rather than a broken stream.
    try:
        first = await anext(chunks, None)
    except BudgetReached as error:
        raise HTTPException(429, "AI budget reached") from error
    except AINotConfigured as error:
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "ai_not_configured") from error
    except Exception as error:  # noqa: BLE001 - the card shows "Couldn't write that"
        log.warning("compose draft failed: %s", type(error).__name__)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "Couldn't write that") from error

    async def events() -> AsyncIterator[bytes]:
        if first is not None:
            yield _sse("delta", {"text": first})
        try:
            async for piece in chunks:
                yield _sse("delta", {"text": piece})
        except Exception as error:  # noqa: BLE001
            log.warning("compose draft stream failed: %s", type(error).__name__)
            yield _sse("error", {"message": "Couldn't write that"})
            return
        yield _sse("done", {})

    return StreamingResponse(events(), media_type="text/event-stream", headers={"Cache-Control": "no-cache"})
