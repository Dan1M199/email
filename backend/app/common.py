"""What every provider shares: errors, the per-account sync lock, folder roles, outgoing MIME and the
token getter that refreshes OAuth access tokens through the vault."""

import asyncio
import uuid
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass, field
from datetime import datetime, timezone
from email.message import EmailMessage
from email.utils import formataddr, make_msgid
from functools import lru_cache
from typing import TYPE_CHECKING, Any

import httpx
from sqlalchemy import func, select

from . import crypto
from .db import engine, sessionmaker

if TYPE_CHECKING:
    from .models import Account, Message

PROVIDER_NAMES = {"gmail": "Gmail", "outlook": "Outlook", "icloud": "iCloud"}
FETCH_CONCURRENCY = 8


# MARK: - Errors


class ReauthRequired(Exception):
    """The grant was revoked or the password no longer works; the account shows "needs you to sign in again"."""


class ProviderError(Exception):
    """The provider refused or failed a request. `service` names it in what the app shows."""

    service = "Your mail provider"


class FolderExists(ProviderError):
    """A folder (or Gmail label) with that name already exists."""


class FolderNotFound(Exception):
    pass


class FolderNotEmpty(ProviderError):
    """iCloud only deletes empty folders (IMAP would delete the mail with it)."""


# MARK: - Folder roles

# The app's folder roles, in switcher order (C2.2).
FOLDER_ROLE_ORDER = ["inbox", "starred", "snoozed", "sent", "drafts", "archive", "junk", "trash"]
ROLE_NAMES = {
    "inbox": "Inbox", "starred": "Starred", "snoozed": "Snoozed", "sent": "Sent",
    "drafts": "Drafts", "archive": "Archive", "junk": "Junk", "trash": "Trash",
}
# Move destinations the app can name without knowing a provider's folder IDs.
ARCHIVE = "ARCHIVE"


# MARK: - HTTP and concurrency


@lru_cache
def http_client() -> httpx.AsyncClient:
    return httpx.AsyncClient(timeout=30)


async def gather(items: Iterable[str], fetch: Callable[[str], Awaitable[Any]]) -> dict[str, Any]:
    """`fetch` for each item, a few at a time; results by item."""
    semaphore = asyncio.Semaphore(FETCH_CONCURRENCY)

    async def one(item: str) -> tuple[str, Any]:
        async with semaphore:
            return item, await fetch(item)

    return dict(await asyncio.gather(*(one(item) for item in items)))


def _lock_key(account_id: uuid.UUID) -> int:
    return account_id.int & 0x7FFF_FFFF_FFFF_FFFF


async def with_account_lock(account_id: uuid.UUID, work: Callable[[], Awaitable[Any]], wait: bool) -> bool:
    """Runs `work` while holding this account's sync lock (shared by the API and the worker).
    Returns False without running when `wait` is False and someone else is syncing."""
    async with engine().connect() as connection:
        key = _lock_key(account_id)
        if wait:
            await connection.execute(select(func.pg_advisory_lock(key)))
        elif not (await connection.execute(select(func.pg_try_advisory_lock(key)))).scalar_one():
            return False
        await connection.commit()
        try:
            await work()
        finally:
            await connection.execute(select(func.pg_advisory_unlock(key)))
            await connection.commit()
    return True


# MARK: - Tokens


async def mark_needs_reauth(account_id: uuid.UUID) -> None:
    from .models import Account

    async with sessionmaker()() as session:
        account = await session.get(Account, account_id)
        if account:
            account.status = "needs_reauth"
        await session.commit()


def token_getter(
    account_id: uuid.UUID, refresh: Callable[[str], Awaitable[Any]]
) -> Callable[[bool], Awaitable[str]]:
    """OAuth access tokens come from the vault and are refreshed there with `refresh(refresh_token)`,
    which returns a token set (`access_token`, `expires_at`, `refresh_token`). A revoked grant marks
    the account."""
    from .models import ProviderToken

    async def get(force_refresh: bool) -> str:
        async with sessionmaker()() as session:
            token = await session.get(ProviderToken, account_id)
            if token is None:
                raise ReauthRequired("no token")
            now = datetime.now(timezone.utc)
            if not force_refresh and token.access_token and token.access_expires_at and token.access_expires_at > now:
                return crypto.decrypt(token.access_token) or ""
            try:
                fresh = await refresh(crypto.decrypt(token.refresh_token) or "")
            except ReauthRequired:
                await session.rollback()
                await mark_needs_reauth(account_id)
                raise
            token.access_token = crypto.encrypt(fresh.access_token)
            token.access_expires_at = fresh.expires_at
            # Microsoft rotates refresh tokens; Google sometimes does.
            if fresh.refresh_token:
                token.refresh_token = crypto.encrypt(fresh.refresh_token) or b""
            await session.commit()
            return fresh.access_token

    return get


# MARK: - Outgoing mail


# Attachments a provider takes in one message (bytes of the files, before MIME's base64 growth).
# Gmail allows 25 MB; Outlook.com and iCloud about 20 MB.
ATTACHMENT_LIMITS = {"gmail": 25 * 1024 * 1024, "outlook": 20 * 1024 * 1024, "icloud": 20 * 1024 * 1024}


@dataclass
class Attachment:
    filename: str
    content_type: str
    data: bytes
    # Set for an image shown in the HTML body (`<img src="cid:...">`); it goes in multipart/related.
    content_id: str | None = None


@dataclass
class Outgoing:
    """One message as Compose wrote it (C7): plain text plus the HTML of the formatted body, and files."""

    to: list[str]
    subject: str
    text: str
    cc: list[str] = field(default_factory=list)
    bcc: list[str] = field(default_factory=list)
    html: str | None = None
    attachments: list[Attachment] = field(default_factory=list)
    reply_to: "Message | None" = None


def build_mime(account: "Account", outgoing: Outgoing, *, include_bcc: bool = True) -> EmailMessage:
    """multipart/mixed( multipart/alternative( text, multipart/related( html, inline images ) ), files ).
    Parts collapse when empty: text only is a single text/plain part. `include_bcc` False leaves the Bcc
    header out (SMTP takes Bcc as envelope recipients only)."""
    mime = EmailMessage()
    mime["From"] = formataddr(("", account.email))
    if outgoing.to:
        mime["To"] = ", ".join(outgoing.to)
    if outgoing.cc:
        mime["Cc"] = ", ".join(outgoing.cc)
    if outgoing.bcc and include_bcc:
        mime["Bcc"] = ", ".join(outgoing.bcc)
    mime["Subject"] = outgoing.subject
    mime["Message-ID"] = make_msgid(domain=account.email.split("@")[-1])
    reply_to = outgoing.reply_to
    if reply_to is not None and reply_to.rfc_message_id:
        mime["In-Reply-To"] = reply_to.rfc_message_id
        mime["References"] = " ".join(filter(None, [reply_to.references, reply_to.rfc_message_id]))
    mime.set_content(outgoing.text)
    if outgoing.html:
        mime.add_alternative(outgoing.html, subtype="html")
        html_part = mime.get_payload()[-1]
        for item in outgoing.attachments:
            if item.content_id:
                maintype, _, subtype = item.content_type.partition("/")
                html_part.add_related(
                    item.data, maintype=maintype, subtype=subtype or "octet-stream",
                    cid=f"<{item.content_id}>", filename=item.filename, disposition="inline",
                )
    for item in outgoing.attachments:
        if item.content_id and outgoing.html:
            continue
        maintype, _, subtype = item.content_type.partition("/")
        mime.add_attachment(item.data, maintype=maintype or "application", subtype=subtype or "octet-stream", filename=item.filename)
    return mime


def attachment_bytes(outgoing: Outgoing) -> int:
    return sum(len(item.data) for item in outgoing.attachments)
