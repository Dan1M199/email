"""Gmail ⇄ Postgres: first sync, incremental history sync, actions, bodies, send, snooze wake-ups.

Network calls happen before rows are touched, so the change-number lock (models.CHANGE_LOCK_KEY) is
only held for short database writes.
"""

import asyncio
import logging
import uuid
from collections.abc import Awaitable, Callable, Iterable
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
from email.utils import formataddr, make_msgid
from functools import lru_cache
from typing import Any, Literal

import httpx
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from .. import crypto
from ..config import Settings
from ..db import engine, sessionmaker
from ..models import Account, Message, ProviderToken
from . import oauth
from .client import FakeGmailClient, GmailClient, GoogleGmailClient, HistoryExpired
from .parse import Body, extract_body, row_fields

log = logging.getLogger(__name__)

Op = Literal["archive", "unarchive", "trash", "untrash", "read", "unread", "pin", "unpin", "snooze", "unsnooze", "move", "unmove"]
FETCH_CONCURRENCY = 8
WRITE_CHUNK = 100


@lru_cache
def http_client() -> httpx.AsyncClient:
    return httpx.AsyncClient(timeout=30)


# MARK: - Tokens and clients


def token_getter(account_id: uuid.UUID, settings: Settings) -> Callable[[bool], Awaitable[str]]:
    """Access tokens come from the vault and are refreshed there; a revoked grant marks the account."""

    async def get(force_refresh: bool) -> str:
        async with sessionmaker()() as session:
            token = await session.get(ProviderToken, account_id)
            if token is None:
                raise oauth.ReauthRequired("no token")
            now = datetime.now(timezone.utc)
            if not force_refresh and token.access_token and token.access_expires_at and token.access_expires_at > now:
                return crypto.decrypt(token.access_token) or ""
            try:
                fresh = await oauth.refresh(http_client(), settings, crypto.decrypt(token.refresh_token) or "")
            except oauth.ReauthRequired:
                account = await session.get(Account, account_id)
                if account:
                    account.status = "needs_reauth"
                await session.commit()
                raise
            token.access_token = crypto.encrypt(fresh.access_token)
            token.access_expires_at = fresh.expires_at
            if fresh.refresh_token:
                token.refresh_token = crypto.encrypt(fresh.refresh_token) or b""
            await session.commit()
            return fresh.access_token

    return get


def client_for(account: Account, settings: Settings) -> GmailClient:
    if settings.gmail_client == "fake":
        if not settings.is_dev:
            raise RuntimeError("GMAIL_CLIENT=fake is only allowed with APP_ENV=dev")
        return FakeGmailClient(account.email)
    return GoogleGmailClient(http_client(), token_getter(account.id, settings), mailbox=str(account.id))


# MARK: - Locking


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


# MARK: - Upserts


def _apply_resource(message: Message, resource: dict[str, Any], account: Account) -> None:
    fields = row_fields(resource)
    message.thread_id = fields.thread_id
    message.from_name = fields.from_name
    message.from_email = fields.from_email
    message.to = fields.to
    message.cc = fields.cc
    message.subject = fields.subject
    message.snippet = fields.snippet
    message.received_at = fields.received_at
    message.has_attachments = fields.has_attachments
    message.rfc_message_id = fields.rfc_message_id
    message.references = fields.references
    message.list_unsubscribe = fields.list_unsubscribe
    message.list_unsubscribe_post = fields.list_unsubscribe_post
    _apply_labels(message, fields.label_ids, account)


def _apply_labels(message: Message, label_ids: list[str], account: Account) -> None:
    message.apply_labels(label_ids)
    message.gone = False
    # Moved back to the inbox (or out of our snooze label) somewhere else: no longer snoozed.
    if message.snoozed_until is not None:
        if message.in_inbox or (account.snooze_label_id and account.snooze_label_id not in label_ids):
            message.snoozed_until = None


async def _gather(items: Iterable[str], fetch: Callable[[str], Awaitable[Any]]) -> dict[str, Any]:
    semaphore = asyncio.Semaphore(FETCH_CONCURRENCY)

    async def one(item: str) -> tuple[str, Any]:
        async with semaphore:
            return item, await fetch(item)

    return dict(await asyncio.gather(*(one(item) for item in items)))


async def _known(session: AsyncSession, account: Account, provider_ids: Iterable[str]) -> dict[str, Message]:
    ids = list(provider_ids)
    if not ids:
        return {}
    rows = await session.execute(
        select(Message).where(Message.account_id == account.id, Message.provider_id.in_(ids))
    )
    return {message.provider_id: message for message in rows.scalars()}


async def _write_resources(
    session: AsyncSession,
    account: Account,
    metadata: dict[str, dict[str, Any] | None],
    labels: dict[str, dict[str, Any] | None],
) -> None:
    """Writes fetched metadata (new messages) and label sets (known messages); None means it's gone."""
    known = await _known(session, account, [*metadata, *labels])
    for provider_id, resource in metadata.items():
        message = known.get(provider_id)
        if resource is None:
            if message:
                message.gone = True
            continue
        if message is None:
            message = Message(account_id=account.id, provider_id=provider_id)
            session.add(message)
        _apply_resource(message, resource, account)
    for provider_id, resource in labels.items():
        message = known.get(provider_id)
        if message is None:
            continue
        if resource is None:
            message.gone = True
        else:
            _apply_labels(message, resource.get("labelIds", []), account)
    await session.commit()


# MARK: - Sync


async def initial_sync(session: AsyncSession, account: Account, client: GmailClient, settings: Settings) -> None:
    """Most recent inbox mail (GMAIL_INITIAL_SYNC_LIMIT), plus a recheck of anything we already show."""
    profile = await client.get_profile()
    # Taken before listing, so nothing that changes during the listing is missed.
    history_id = int(profile["historyId"])
    inbox_ids = await client.list_inbox_ids(settings.gmail_initial_sync_limit)

    shown = await session.execute(
        select(Message.provider_id).where(
            Message.account_id == account.id, Message.gone.is_(False), Message.is_trashed.is_(False)
        )
    )
    shown_ids = set(shown.scalars())
    new_ids = [provider_id for provider_id in inbox_ids if provider_id not in shown_ids]
    recheck_ids = list(shown_ids)

    for start in range(0, len(new_ids), WRITE_CHUNK):
        chunk = new_ids[start:start + WRITE_CHUNK]
        await _write_resources(session, account, await _gather(chunk, client.get_metadata), {})
    for start in range(0, len(recheck_ids), WRITE_CHUNK):
        chunk = recheck_ids[start:start + WRITE_CHUNK]
        await _write_resources(session, account, {}, await _gather(chunk, client.get_labels_only))

    account.history_id = history_id
    account.last_sync_at = datetime.now(timezone.utc)
    await session.commit()


async def incremental_sync(session: AsyncSession, account: Account, client: GmailClient) -> int:
    """Applies Gmail's change history since the last sync. Returns how many messages changed."""
    assert account.history_id is not None
    records, latest = await client.list_history(account.history_id)
    deleted: set[str] = set()
    touched: set[str] = set()
    for record in records:
        for item in record.get("messagesDeleted", []):
            deleted.add(item["message"]["id"])
        for key in ("messagesAdded", "labelsAdded", "labelsRemoved"):
            for item in record.get(key, []):
                touched.add(item["message"]["id"])
    touched -= deleted

    known = await _known(session, account, touched | deleted)
    for provider_id in deleted:
        if provider_id in known:
            known[provider_id].gone = True
    await session.commit()

    known_ids = [provider_id for provider_id in touched if provider_id in known]
    unknown_ids = [provider_id for provider_id in touched if provider_id not in known]
    labels = await _gather(known_ids, client.get_labels_only)
    # New to us: only worth storing if it's in the inbox (sent mail, drafts and archive stay out).
    candidates = await _gather(unknown_ids, client.get_labels_only)
    inbound = [pid for pid, resource in candidates.items() if resource and "INBOX" in resource.get("labelIds", [])]
    metadata = await _gather(inbound, client.get_metadata)
    await _write_resources(session, account, metadata, labels)

    account.history_id = latest
    account.last_sync_at = datetime.now(timezone.utc)
    await session.commit()
    return len(deleted) + len(known_ids) + len(inbound)


async def sync_account(account_id: uuid.UUID, settings: Settings, wait: bool = True) -> None:
    """Full or incremental sync for one account, under its lock. Safe to call from API and worker.
    With `wait` False it skips the account when another sync of it is already running."""

    async def work() -> None:
        async with sessionmaker()() as session:
            account = await session.get(Account, account_id)
            if account is None or account.status != "ok":
                return
            client = client_for(account, settings)
            try:
                if account.history_id is None:
                    await initial_sync(session, account, client, settings)
                else:
                    try:
                        await incremental_sync(session, account, client)
                    except HistoryExpired:
                        log.info("history expired for %s; full resync", account.email)
                        await session.rollback()
                        await session.refresh(account)  # rollback expired it
                        await initial_sync(session, account, client, settings)
            except oauth.ReauthRequired:
                await session.rollback()
                await session.refresh(account)  # rollback expired it
                account.status = "needs_reauth"
                await session.commit()

    await with_account_lock(account_id, work, wait=wait)


# MARK: - Actions


async def ensure_snooze_label(account: Account, client: GmailClient, settings: Settings) -> str:
    if account.snooze_label_id:
        return account.snooze_label_id
    for label in await client.list_labels():
        if label.get("name") == settings.gmail_snooze_label:
            account.snooze_label_id = label["id"]
            return label["id"]
    account.snooze_label_id = await client.create_label(settings.gmail_snooze_label)
    return account.snooze_label_id


def _label_change(
    op: Op, label_id: str | None, snooze_label: str | None, from_label_id: str | None = None
) -> tuple[list[str], list[str]]:
    # From ARCHIVE (Sent, Starred, Archive…): the mail leaves nothing, it only gains the label.
    source = "" if from_label_id == ARCHIVE else (from_label_id or "INBOX")
    target = "" if label_id == ARCHIVE else (label_id or "")
    match op:
        case "archive":
            return [], ["INBOX"]
        case "unarchive":
            return ["INBOX"], []
        case "read":
            return [], ["UNREAD"]
        case "unread":
            return ["UNREAD"], []
        case "pin":
            return ["STARRED"], []
        case "unpin":
            return [], ["STARRED"]
        case "snooze":
            return [snooze_label or ""], ["INBOX"]
        case "unsnooze":
            return ["INBOX"], [snooze_label] if snooze_label else []
        case "move":
            return [target], [source]
        case "unmove":
            return [source], [target]
        case _:
            return [], []


async def apply_action(
    session: AsyncSession,
    user_id: uuid.UUID,
    op: Op,
    message_ids: list[uuid.UUID],
    settings: Settings,
    until: datetime | None = None,
    label_id: str | None = None,
    from_label_id: str | None = None,
) -> list[Message]:
    """Runs one action on Gmail, then records the resulting labels so the app sees it on its next sync
    without waiting for Gmail's history."""
    rows = await session.execute(
        select(Message, Account)
        .join(Account, Message.account_id == Account.id)
        .where(Message.id.in_(message_ids), Account.user_id == user_id)
    )
    by_account: dict[uuid.UUID, tuple[Account, list[Message]]] = {}
    for message, account in rows.all():
        by_account.setdefault(account.id, (account, []))[1].append(message)

    updated: list[Message] = []
    for account, messages in by_account.values():
        client = client_for(account, settings)
        provider_ids = [message.provider_id for message in messages]
        snooze_label = None
        if op in ("snooze", "unsnooze"):
            snooze_label = await ensure_snooze_label(account, client, settings)

        # Network first.
        if op == "trash":
            for provider_id in provider_ids:
                await client.trash(provider_id)
        elif op == "untrash":
            for provider_id in provider_ids:
                await client.untrash(provider_id)
            # Undo of Delete: back where it was (the app only deletes inbox mail).
            await client.modify(provider_ids, ["INBOX"], [])
        else:
            add, remove = _label_change(op, label_id, snooze_label, from_label_id)
            add = [label for label in add if label]
            remove = [label for label in remove if label]
            # Trash has its own calls (Restore = out of Trash, Undo of a move into Trash).
            if "TRASH" in remove:
                for provider_id in provider_ids:
                    await client.untrash(provider_id)
                remove.remove("TRASH")
            if add or remove:
                await client.modify(provider_ids, [label for label in add if label != "TRASH"], remove)
            if "TRASH" in add:
                for provider_id in provider_ids:
                    await client.trash(provider_id)

        # Then the rows.
        for message in messages:
            labels = set(message.label_ids)
            if op == "trash":
                labels = (labels - {"INBOX"}) | {"TRASH"}
            elif op == "untrash":
                labels = (labels - {"TRASH"}) | {"INBOX"}
            else:
                add, remove = _label_change(op, label_id, snooze_label, from_label_id)
                labels = (labels | {label for label in add if label}) - set(remove)
            if op == "snooze":
                message.snoozed_until = until
            elif op in ("unsnooze", "unarchive", "untrash"):
                message.snoozed_until = None
            message.apply_labels(sorted(labels))
            updated.append(message)
    await session.commit()
    return updated


# MARK: - Folders

# The app's folder roles, in switcher order, and the Gmail label each one reads (C2.2).
# Snoozed reads our snooze label; Archive is a search (Gmail's All Mail minus everything filed elsewhere).
FOLDER_ROLES: list[tuple[str, str | None]] = [
    ("inbox", "INBOX"),
    ("starred", "STARRED"),
    ("snoozed", None),
    ("sent", "SENT"),
    ("drafts", "DRAFT"),
    ("archive", None),
    ("junk", "SPAM"),
    ("trash", "TRASH"),
]
ROLE_NAMES = {
    "inbox": "Inbox", "starred": "Starred", "snoozed": "Snoozed", "sent": "Sent",
    "drafts": "Drafts", "archive": "Archive", "junk": "Junk", "trash": "Trash",
}
ARCHIVE_QUERY = "-in:inbox -in:spam -in:trash -in:draft -in:sent -in:chats"
# Destinations the app can move mail to without knowing Gmail's label IDs.
ARCHIVE = "ARCHIVE"


class FolderNotFound(Exception):
    pass


def _is_hidden_label(label: dict[str, Any], settings: Settings) -> bool:
    return label.get("type") != "user" or label.get("name") == settings.gmail_snooze_label


async def account_folders(account: Account, settings: Settings) -> list[dict[str, Any]]:
    """The account's folders with counts: the system roles in fixed order, then its own labels by path.
    Labels nest by "/" in their names, the way Gmail shows them."""
    client = client_for(account, settings)
    labels = await client.list_labels()
    snooze_id = account.snooze_label_id or next(
        (label["id"] for label in labels if label.get("name") == settings.gmail_snooze_label), None
    )
    user = sorted((label for label in labels if not _is_hidden_label(label, settings)), key=lambda l: l["name"].lower())
    wanted = [label_id for _, label_id in FOLDER_ROLES if label_id] + ([snooze_id] if snooze_id else [])
    wanted += [label["id"] for label in user]
    details = await _gather(wanted, client.get_label)

    def counts(label_id: str | None) -> tuple[int | None, int | None]:
        detail = details.get(label_id) if label_id else None
        if not detail:
            return None, None
        return detail.get("messagesUnread"), detail.get("messagesTotal")

    folders: list[dict[str, Any]] = []
    for role, label_id in FOLDER_ROLES:
        unread, total = counts(snooze_id if role == "snoozed" else label_id)
        if role == "snoozed" and snooze_id is None:
            unread, total = 0, 0
        folders.append({
            "id": role, "role": role, "name": ROLE_NAMES[role], "path": ROLE_NAMES[role],
            "parent_id": None, "unread": unread, "total": total,
        })
    by_path = {label["name"]: label["id"] for label in user}
    for label in user:
        path = label["name"]
        parent_path, _, leaf = path.rpartition("/")
        unread, total = counts(label["id"])
        folders.append({
            "id": label["id"], "role": None, "name": leaf or path, "path": path,
            "parent_id": by_path.get(parent_path) if parent_path else None, "unread": unread, "total": total,
        })
    return folders


def _resolve_folder(account: Account, folder: str) -> tuple[str | None, str | None]:
    """(label id, search query) for a role name or one of the account's label IDs."""
    if folder == "archive":
        return None, ARCHIVE_QUERY
    if folder == "snoozed":
        if not account.snooze_label_id:
            raise FolderNotFound(folder)
        return account.snooze_label_id, None
    for role, label_id in FOLDER_ROLES:
        if role == folder:
            return label_id, None
    return folder, None


async def folder_page(
    account: Account, folder: str, page_token: str | None, limit: int, settings: Settings
) -> tuple[list[Message], str | None]:
    """One page of a folder, newest first. Messages we haven't seen are stored (not shown in the inbox),
    so every action works on them the same way as on inbox mail."""
    client = client_for(account, settings)
    if folder == "snoozed" and not account.snooze_label_id:
        return [], None
    label_id, query = _resolve_folder(account, folder)
    provider_ids, next_token = await client.list_ids(label_id, query, page_token, limit)
    if not provider_ids:
        return [], next_token

    async with sessionmaker()() as session:
        known = set((await _known(session, account, provider_ids)).keys())
    metadata = await _gather([pid for pid in provider_ids if pid not in known], client.get_metadata)
    labels = await _gather([pid for pid in provider_ids if pid in known], client.get_labels_only)

    async def write() -> None:
        async with sessionmaker()() as session:
            fresh = await session.get(Account, account.id)
            if fresh is not None:
                await _write_resources(session, fresh, metadata, labels)

    # Shares the sync lock, so a sync of the same account can't insert the same message twice.
    await with_account_lock(account.id, write, wait=True)
    async with sessionmaker()() as session:
        rows = await _known(session, account, provider_ids)
    ordered = [rows[pid] for pid in provider_ids if pid in rows and not rows[pid].gone]
    return ordered, next_token


async def create_folder(account: Account, name: str, parent_path: str | None, settings: Settings) -> str:
    path = f"{parent_path}/{name}" if parent_path else name
    return await client_for(account, settings).create_label(path)


async def rename_folder(account: Account, label_id: str, name: str, settings: Settings) -> None:
    """Renames the label and moves its nested labels with it ("Work/Clients" follows "Work")."""
    client = client_for(account, settings)
    labels = [label for label in await client.list_labels() if not _is_hidden_label(label, settings)]
    target = next((label for label in labels if label["id"] == label_id), None)
    if target is None:
        raise FolderNotFound(label_id)
    old_path = target["name"]
    parent_path, _, _ = old_path.rpartition("/")
    new_path = f"{parent_path}/{name}" if parent_path else name
    if new_path == old_path:
        return
    await client.rename_label(label_id, new_path)
    for label in labels:
        if label["name"].startswith(old_path + "/"):
            await client.rename_label(label["id"], new_path + label["name"][len(old_path):])


async def delete_folder(account: Account, label_id: str, settings: Settings) -> None:
    """Deletes the label only: its mail keeps every other label, and nested labels stay."""
    client = client_for(account, settings)
    labels = await client.list_labels()
    target = next((label for label in labels if label["id"] == label_id), None)
    if target is None or _is_hidden_label(target, settings):
        raise FolderNotFound(label_id)
    await client.delete_label(label_id)


async def user_labels(account: Account, settings: Settings) -> list[dict[str, str]]:
    """Move destinations: the account's own labels, minus our snooze label."""
    labels = await client_for(account, settings).list_labels()
    return sorted(
        (
            {"id": label["id"], "name": label["name"]}
            for label in labels
            if label.get("type") == "user" and label.get("name") != settings.gmail_snooze_label
        ),
        key=lambda label: label["name"].lower(),
    )


# MARK: - Body


async def message_body(session: AsyncSession, message: Message, account: Account, settings: Settings) -> Body:
    """The body as sent, downloaded on first open and kept encrypted."""
    if message.body_fetched_at is not None:
        return Body(html=crypto.decrypt(message.body_html), text=crypto.decrypt(message.body_text))
    client = client_for(account, settings)
    resource = await client.get_full(message.provider_id)
    body = await extract_body(resource, lambda attachment_id: client.get_attachment(message.provider_id, attachment_id))
    message.body_html = crypto.encrypt(body.html)
    message.body_text = crypto.encrypt(body.text)
    message.body_fetched_at = datetime.now(timezone.utc)
    await session.commit()
    return body


# MARK: - Send


def build_mime(
    account: Account,
    to: list[str],
    cc: list[str],
    subject: str,
    text: str,
    reply_to: Message | None,
) -> EmailMessage:
    mime = EmailMessage()
    mime["From"] = formataddr(("", account.email))
    mime["To"] = ", ".join(to)
    if cc:
        mime["Cc"] = ", ".join(cc)
    mime["Subject"] = subject
    mime["Message-ID"] = make_msgid(domain=account.email.split("@")[-1])
    if reply_to is not None and reply_to.rfc_message_id:
        mime["In-Reply-To"] = reply_to.rfc_message_id
        mime["References"] = " ".join(filter(None, [reply_to.references, reply_to.rfc_message_id]))
    mime.set_content(text)
    return mime


async def send(
    account: Account,
    to: list[str],
    cc: list[str],
    subject: str,
    text: str,
    reply_to: Message | None,
    settings: Settings,
) -> str:
    mime = build_mime(account, to, cc, subject, text, reply_to)
    thread_id = reply_to.thread_id if reply_to is not None and reply_to.account_id == account.id else None
    return await client_for(account, settings).send(bytes(mime), thread_id)


# MARK: - Worker jobs


async def wake_snoozed(settings: Settings) -> int:
    """Snoozed mail whose time has come goes back to the inbox, unread (like Gmail's own snooze)."""
    now = datetime.now(timezone.utc)
    async with sessionmaker()() as session:
        rows = await session.execute(
            select(Message, Account)
            .join(Account, Message.account_id == Account.id)
            .where(Message.snoozed_until.is_not(None), Message.snoozed_until <= now, Message.gone.is_(False))
        )
        due: dict[uuid.UUID, tuple[Account, list[Message]]] = {}
        for message, account in rows.all():
            due.setdefault(account.id, (account, []))[1].append(message)
        woke = 0
        for account, messages in due.values():
            if account.status != "ok":
                continue
            client = client_for(account, settings)
            remove = [account.snooze_label_id] if account.snooze_label_id else []
            try:
                await client.modify([m.provider_id for m in messages], ["INBOX", "UNREAD"], remove)
            except oauth.ReauthRequired:
                continue
            for message in messages:
                message.snoozed_until = None
                message.apply_labels(sorted((set(message.label_ids) - set(remove)) | {"INBOX", "UNREAD"}))
                woke += 1
        await session.commit()
        return woke


async def renew_watches(settings: Settings) -> None:
    """Gmail push (users.watch) lasts 7 days; renew a day early."""
    if not settings.gmail_pubsub_topic:
        return
    soon = datetime.now(timezone.utc) + timedelta(days=1)
    async with sessionmaker()() as session:
        accounts = (
            await session.execute(select(Account).where(Account.provider == "gmail", Account.status == "ok"))
        ).scalars()
        for account in accounts:
            if account.watch_expires_at and account.watch_expires_at > soon:
                continue
            try:
                result = await client_for(account, settings).watch(settings.gmail_pubsub_topic)
            except oauth.ReauthRequired:
                continue
            except Exception:  # noqa: BLE001 - keep renewing the others
                log.exception("watch failed for %s", account.email)
                continue
            account.watch_expires_at = datetime.fromtimestamp(int(result["expiration"]) / 1000, tz=timezone.utc)
        await session.commit()
