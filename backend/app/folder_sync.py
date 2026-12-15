"""Outlook and iCloud ⇄ Postgres: inbox sync, actions, folders, bodies, send and snooze wake-ups.

Both providers keep each email in one folder, so actions are moves plus read and flag changes. A row's
`label_ids` hold its folder as "folder:<id>", the role label Gmail would use for that folder (INBOX,
TRASH, SPAM, SENT, DRAFT), and UNREAD / STARRED; `Message.apply_labels` then works the same for every
provider. Network calls happen before rows are touched, as in app/gmail/sync.py.
"""

import logging
import uuid
from datetime import datetime, timezone
from typing import Any

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from . import crypto
from .common import (
    Outgoing,
    ARCHIVE,
    FOLDER_ROLE_ORDER,
    ROLE_NAMES,
    FolderNotFound,
    ReauthRequired,
    build_mime,
    with_account_lock,
)
from .config import Settings
from .db import sessionmaker
from .gmail.parse import Body
from .models import Account, Message
from .remote import Mailbox, Remote, RemoteFolder

log = logging.getLogger(__name__)

FOLDER_PREFIX = "folder:"
ROLE_LABELS = {"inbox": "INBOX", "trash": "TRASH", "junk": "SPAM", "sent": "SENT", "drafts": "DRAFT"}
# What the app sends as a move target, by role.
TARGET_ROLES = {"INBOX": "inbox", "TRASH": "trash", "SPAM": "junk"}
FOLDER_PROVIDERS = ("outlook", "icloud")


def open_mailbox(account: Account, settings: Settings) -> Mailbox:
    if account.provider == "outlook":
        from .outlook.mailbox import OutlookMailbox

        return OutlookMailbox.for_account(account, settings)
    if account.provider == "icloud":
        from .icloud.mailbox import ICloudMailbox

        return ICloudMailbox.for_account(account, settings)
    raise ValueError(f"not a folder provider: {account.provider}")


# MARK: - Rows


def folder_of(message: Message) -> str | None:
    for label in message.label_ids or []:
        if label.startswith(FOLDER_PREFIX):
            return label.removeprefix(FOLDER_PREFIX)
    return None


def _labels(folder_id: str, roles: dict[str, str], is_read: bool, is_flagged: bool) -> list[str]:
    labels = {FOLDER_PREFIX + folder_id}
    for role, role_folder in roles.items():
        if role_folder == folder_id and role in ROLE_LABELS:
            labels.add(ROLE_LABELS[role])
    if not is_read:
        labels.add("UNREAD")
    if is_flagged:
        labels.add("STARRED")
    return sorted(labels)


def _place(message: Message, folder_id: str, roles: dict[str, str], account: Account) -> None:
    """Puts the row in `folder_id`, keeping its read and flag state."""
    message.apply_labels(_labels(folder_id, roles, message.is_read, message.is_pinned))
    message.gone = False
    # Back in the inbox, or out of our snooze folder, somewhere else: no longer snoozed.
    if message.snoozed_until is not None and (message.in_inbox or folder_id != account.snooze_label_id):
        message.snoozed_until = None


def _apply_remote(message: Message, remote: Remote, roles: dict[str, str], account: Account) -> None:
    fields = remote.fields
    if fields is not None:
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
        message.references = fields.references or message.references
        message.list_unsubscribe = fields.list_unsubscribe or message.list_unsubscribe
        message.list_unsubscribe_post = fields.list_unsubscribe_post or message.list_unsubscribe_post
    message.apply_labels(_labels(remote.folder_id, roles, remote.is_read, remote.is_flagged))
    message.gone = False
    if message.snoozed_until is not None and (message.in_inbox or remote.folder_id != account.snooze_label_id):
        message.snoozed_until = None


async def _known(session: AsyncSession, account: Account, provider_ids: list[str]) -> dict[str, Message]:
    if not provider_ids:
        return {}
    rows = await session.execute(
        select(Message).where(Message.account_id == account.id, Message.provider_id.in_(provider_ids))
    )
    return {message.provider_id: message for message in rows.scalars()}


async def _write(
    session: AsyncSession, account: Account, remotes: list[Remote], gone: list[str], roles: dict[str, str]
) -> None:
    known = await _known(session, account, [remote.provider_id for remote in remotes] + gone)
    for remote in remotes:
        message = known.get(remote.provider_id)
        if message is None:
            if remote.fields is None:
                continue
            message = Message(account_id=account.id, provider_id=remote.provider_id)
            session.add(message)
            known[remote.provider_id] = message
        _apply_remote(message, remote, roles, account)
    inbox = roles.get("inbox")
    for provider_id in gone:
        message = known.get(provider_id)
        # Only what still sits in the inbox here: our own moves already placed the row elsewhere.
        if message is not None and folder_of(message) == inbox:
            message.gone = True
    await session.commit()


async def _rekey(session: AsyncSession, account: Account, message: Message, new_id: str) -> None:
    """Follows a move that changed the provider's ID (iCloud). A stale row already holding the new ID
    (a sync that saw the moved mail first) steps aside."""
    if new_id == message.provider_id:
        return
    clash = (await _known(session, account, [new_id])).get(new_id)
    if clash is not None and clash.id != message.id:
        clash.gone = True
        clash.provider_id = f"replaced:{uuid.uuid4()}"
        await session.flush()
    message.provider_id = new_id


# MARK: - Sync


async def sync_account(account_id: uuid.UUID, settings: Settings, wait: bool = True) -> None:
    """Inbox sync for one account, under its lock. Safe to call from the API and the worker."""

    async def work() -> None:
        async with sessionmaker()() as session:
            account = await session.get(Account, account_id)
            if account is None or account.status != "ok":
                return
            mailbox = open_mailbox(account, settings)
            try:
                known = set(
                    (
                        await session.execute(
                            select(Message.provider_id).where(
                                Message.account_id == account.id,
                                Message.in_inbox.is_(True),
                                Message.gone.is_(False),
                            )
                        )
                    ).scalars()
                )
                changes = await mailbox.sync_inbox(dict(account.sync_state or {}), known, settings.initial_sync_limit)
                roles = await mailbox.roles()
                await _write(session, account, changes.upserts, changes.gone, roles)
                account.sync_state = changes.state
                account.last_sync_at = datetime.now(timezone.utc)
                await session.commit()
            except ReauthRequired:
                await session.rollback()
                await session.refresh(account)
                account.status = "needs_reauth"
                await session.commit()

    await with_account_lock(account_id, work, wait=wait)


# MARK: - Actions


async def _ensure_folder(mailbox: Mailbox, name: str) -> str:
    """A top-level folder by name, made if it isn't there."""
    for folder in await mailbox.folders():
        if folder.parent_id is None and folder.role is None and folder.name == name:
            return folder.id
    return await mailbox.create_folder(name, None)


async def ensure_snooze_folder(account: Account, mailbox: Mailbox, settings: Settings) -> str:
    if account.snooze_label_id:
        return account.snooze_label_id
    account.snooze_label_id = await _ensure_folder(mailbox, settings.snooze_folder)
    return account.snooze_label_id


async def _target(mailbox: Mailbox, account: Account, settings: Settings, target: str) -> str:
    """A folder ID for what the app names: INBOX, TRASH, SPAM, ARCHIVE, SNOOZE or a folder ID."""
    roles = await mailbox.roles()
    if target in TARGET_ROLES:
        return roles[TARGET_ROLES[target]]
    if target == ARCHIVE:
        return roles.get("archive") or await _ensure_folder(mailbox, "Archive")
    if target == "SNOOZE":
        return await ensure_snooze_folder(account, mailbox, settings)
    return target


async def apply_action(
    session: AsyncSession,
    user_id: uuid.UUID,
    op: str,
    message_ids: list[uuid.UUID],
    settings: Settings,
    until: datetime | None = None,
    label_id: str | None = None,
    from_label_id: str | None = None,
) -> list[Message]:
    """Runs one action at the provider, then records where the mail is now."""
    rows = await session.execute(
        select(Message, Account)
        .join(Account, Message.account_id == Account.id)
        .where(Message.id.in_(message_ids), Account.user_id == user_id, Account.provider.in_(FOLDER_PROVIDERS))
    )
    by_account: dict[uuid.UUID, tuple[Account, list[Message]]] = {}
    for message, account in rows.all():
        by_account.setdefault(account.id, (account, []))[1].append(message)

    updated: list[Message] = []
    for account, messages in by_account.values():
        mailbox = open_mailbox(account, settings)
        provider_ids = [message.provider_id for message in messages]

        if op in ("read", "unread", "pin", "unpin"):
            if op in ("read", "unread"):
                await mailbox.set_read(provider_ids, op == "read")
            else:
                await mailbox.set_flagged(provider_ids, op == "pin")
            roles = await mailbox.roles()
            for message in messages:
                is_read = op == "read" if op in ("read", "unread") else message.is_read
                is_pinned = op == "pin" if op in ("pin", "unpin") else message.is_pinned
                message.apply_labels(_labels(folder_of(message) or "", roles, is_read, is_pinned))
        else:
            target = {
                "archive": ARCHIVE,
                "unarchive": "INBOX",
                "trash": "TRASH",
                "untrash": "INBOX",
                "snooze": "SNOOZE",
                "unsnooze": "INBOX",
                "move": label_id or "",
                "unmove": from_label_id or "INBOX",
            }.get(op)
            if not target:
                continue
            destination = await _target(mailbox, account, settings, target)
            moving = [message for message in messages if folder_of(message) != destination]
            new_ids = await mailbox.move([message.provider_id for message in moving], destination) if moving else {}
            roles = await mailbox.roles()
            for message in messages:
                await _rekey(session, account, message, new_ids.get(message.provider_id, message.provider_id))
                _place(message, destination, roles, account)
                if op == "snooze":
                    message.snoozed_until = until
                elif op in ("unsnooze", "unarchive", "untrash"):
                    message.snoozed_until = None
        updated += messages
    await session.commit()
    return updated


async def wake_snoozed(settings: Settings) -> int:
    """Snoozed mail whose time has come goes back to the inbox, unread."""
    now = datetime.now(timezone.utc)
    async with sessionmaker()() as session:
        rows = await session.execute(
            select(Message, Account)
            .join(Account, Message.account_id == Account.id)
            .where(
                Account.provider.in_(FOLDER_PROVIDERS),
                Account.status == "ok",
                Message.snoozed_until.is_not(None),
                Message.snoozed_until <= now,
                Message.gone.is_(False),
            )
        )
        due: dict[uuid.UUID, tuple[Account, list[Message]]] = {}
        for message, account in rows.all():
            due.setdefault(account.id, (account, []))[1].append(message)
        woke = 0
        for account, messages in due.values():
            mailbox = open_mailbox(account, settings)
            try:
                roles = await mailbox.roles()
                inbox = roles["inbox"]
                moving = [message for message in messages if folder_of(message) != inbox]
                new_ids = await mailbox.move([m.provider_id for m in moving], inbox) if moving else {}
                for message in messages:
                    await _rekey(session, account, message, new_ids.get(message.provider_id, message.provider_id))
                await mailbox.set_read([message.provider_id for message in messages], False)
            except ReauthRequired:
                continue
            except Exception:  # noqa: BLE001 - keep waking the other accounts
                log.exception("snooze wake-up failed for %s", account.email)
                continue
            for message in messages:
                message.snoozed_until = None
                message.apply_labels(_labels(inbox, roles, False, message.is_pinned))
                message.gone = False
                woke += 1
        await session.commit()
        return woke


# MARK: - Folders


def _paths(folders: list[RemoteFolder]) -> dict[str, str]:
    """Each folder's path, "Parent/Child", from the top-level folder down (system parents included)."""
    by_id = {folder.id: folder for folder in folders}
    paths: dict[str, str] = {}

    def path(folder: RemoteFolder, depth: int = 0) -> str:
        if folder.id in paths:
            return paths[folder.id]
        parent = by_id.get(folder.parent_id) if folder.parent_id else None
        if parent is None or depth > 20:
            result = ROLE_NAMES.get(folder.role or "", folder.name) if folder.role else folder.name
        else:
            result = f"{path(parent, depth + 1)}/{folder.name}"
        paths[folder.id] = result
        return result

    for folder in folders:
        path(folder)
    return paths


def _user_folders(folders: list[RemoteFolder], account: Account) -> list[RemoteFolder]:
    return [folder for folder in folders if folder.role is None and folder.id != account.snooze_label_id]


async def account_folders(account: Account, settings: Settings) -> list[dict[str, Any]]:
    """The system roles in fixed order, then the account's own folders by path (C2.2)."""
    mailbox = open_mailbox(account, settings)
    folders = await mailbox.folders()
    roles = await mailbox.roles()
    by_id = {folder.id: folder for folder in folders}
    result: list[dict[str, Any]] = []
    for role in FOLDER_ROLE_ORDER:
        folder_id = account.snooze_label_id if role == "snoozed" else roles.get(role)
        folder = by_id.get(folder_id) if folder_id else None
        if role == "starred":
            unread, total = None, None  # flagged mail spans folders; neither provider counts it cheaply
        elif folder is None:
            unread, total = 0, 0
        else:
            unread, total = folder.unread, folder.total
        result.append({
            "id": role, "role": role, "name": ROLE_NAMES[role], "path": ROLE_NAMES[role],
            "parent_id": None, "unread": unread, "total": total,
        })
    paths = _paths(folders)
    users = _user_folders(folders, account)
    user_ids = {folder.id for folder in users}
    for folder in sorted(users, key=lambda f: paths[f.id].lower()):
        result.append({
            "id": folder.id, "role": None, "name": folder.name, "path": paths[folder.id],
            # Nested under another of the account's own folders; under a system folder it shows at the top.
            "parent_id": folder.parent_id if folder.parent_id in user_ids else None,
            "unread": folder.unread, "total": folder.total,
        })
    return result


async def user_labels(account: Account, settings: Settings) -> list[dict[str, str]]:
    """Move destinations: the account's own folders."""
    folders = await open_mailbox(account, settings).folders()
    paths = _paths(folders)
    return sorted(
        ({"id": folder.id, "name": paths[folder.id]} for folder in _user_folders(folders, account)),
        key=lambda label: label["name"].lower(),
    )


async def _folder_id(mailbox: Mailbox, account: Account, folder: str) -> str | None:
    """None for Starred (flagged mail). Raises FolderNotFound for a folder the account doesn't have."""
    if folder == "starred":
        return None
    if folder == "snoozed":
        if not account.snooze_label_id:
            raise FolderNotFound(folder)
        return account.snooze_label_id
    if folder in FOLDER_ROLE_ORDER:
        role_id = (await mailbox.roles()).get(folder)
        if role_id is None:
            raise FolderNotFound(folder)
        return role_id
    if folder not in {f.id for f in await mailbox.folders()}:
        raise FolderNotFound(folder)
    return folder


async def folder_page(
    account: Account, folder: str, page_token: str | None, limit: int, settings: Settings
) -> tuple[list[Message], str | None]:
    """One page of a folder, newest first. Mail we hadn't seen is stored (not shown in the inbox), so
    every action works on it the same way as on inbox mail."""
    mailbox = open_mailbox(account, settings)
    try:
        folder_id = await _folder_id(mailbox, account, folder)
    except FolderNotFound:
        if folder in ("snoozed", "archive"):
            return [], None  # nothing snoozed yet; no Archive folder yet
        raise
    remotes, next_token = await mailbox.page(folder_id, page_token, limit)
    roles = await mailbox.roles()

    async def write() -> None:
        async with sessionmaker()() as session:
            fresh = await session.get(Account, account.id)
            if fresh is not None:
                await _write(session, fresh, remotes, [], roles)

    # Shares the sync lock, so a sync of the same account can't insert the same message twice.
    await with_account_lock(account.id, write, wait=True)
    async with sessionmaker()() as session:
        rows = await _known(session, account, [remote.provider_id for remote in remotes])
    ordered = [rows[r.provider_id] for r in remotes if r.provider_id in rows and not rows[r.provider_id].gone]
    return ordered, next_token


async def create_folder(account: Account, name: str, parent_id: str | None, settings: Settings) -> str:
    mailbox = open_mailbox(account, settings)
    if parent_id is not None and parent_id not in {folder.id for folder in await mailbox.folders()}:
        raise FolderNotFound(parent_id)
    return await mailbox.create_folder(name, parent_id)


async def rename_folder(account: Account, folder_id: str, name: str, settings: Settings) -> None:
    """Folders inside it move with it (both providers rename the whole branch)."""
    mailbox = open_mailbox(account, settings)
    folders = {folder.id: folder for folder in _user_folders(await mailbox.folders(), account)}
    if folder_id not in folders:
        raise FolderNotFound(folder_id)
    if folders[folder_id].name != name:
        await mailbox.rename_folder(folder_id, name)


async def delete_folder(account: Account, folder_id: str, settings: Settings) -> None:
    """Outlook moves the folder and its mail to Deleted Items; iCloud only deletes an empty folder."""
    mailbox = open_mailbox(account, settings)
    if folder_id not in {folder.id for folder in _user_folders(await mailbox.folders(), account)}:
        raise FolderNotFound(folder_id)
    await mailbox.delete_folder(folder_id)


# MARK: - Body and send


async def message_body(session: AsyncSession, message: Message, account: Account, settings: Settings) -> Body:
    """The body as sent, downloaded on first open and kept encrypted. The headers that come with it
    fill in what the list sync leaves out (List-Unsubscribe, References)."""
    if message.body_fetched_at is not None:
        return Body(html=crypto.decrypt(message.body_html), text=crypto.decrypt(message.body_text),
                    authentication=message.authentication)
    body, headers = await open_mailbox(account, settings).body(message.provider_id)
    message.authentication = body.authentication
    message.body_html = crypto.encrypt(body.html)
    message.body_text = crypto.encrypt(body.text)
    message.body_fetched_at = datetime.now(timezone.utc)
    message.list_unsubscribe = headers.get("list-unsubscribe") or message.list_unsubscribe
    message.list_unsubscribe_post = headers.get("list-unsubscribe-post") or message.list_unsubscribe_post
    message.references = headers.get("references") or message.references
    await session.commit()
    return body


async def send(account: Account, outgoing: Outgoing, settings: Settings) -> str:
    mime = build_mime(account, outgoing)
    await open_mailbox(account, settings).send(mime)
    return str(mime["Message-ID"])


async def save_draft(account: Account, outgoing: Outgoing, draft_id: str | None, settings: Settings) -> str:
    """Outlook and iCloud can't edit a draft's MIME in place: file the new copy, then drop the old one."""
    mailbox = open_mailbox(account, settings)
    new_id = await mailbox.save_draft(build_mime(account, outgoing))
    if draft_id and draft_id != new_id:
        await mailbox.delete_draft(draft_id)
    return new_id


async def delete_draft(account: Account, draft_id: str, settings: Settings) -> None:
    await open_mailbox(account, settings).delete_draft(draft_id)
