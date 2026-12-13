"""Routes each account to its engine: Gmail's (labels, app/gmail/sync.py) or the folder engine for
Outlook and iCloud (app/folder_sync.py). The API and the worker call only this module."""

import uuid
from datetime import datetime
from types import ModuleType
from typing import Any

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from . import folder_sync
from .common import FolderNotFound, Outgoing
from .config import Settings
from .db import sessionmaker
from .gmail import sync as gmail
from .gmail.parse import Body
from .models import Account, Message


def engine_for(provider: str) -> ModuleType:
    return gmail if provider == "gmail" else folder_sync


async def sync_account(account_id: uuid.UUID, settings: Settings, wait: bool = True) -> None:
    async with sessionmaker()() as session:
        account = await session.get(Account, account_id)
    if account is not None:
        await engine_for(account.provider).sync_account(account_id, settings, wait=wait)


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
    """One action across accounts of any provider (a multi-select can span all three)."""
    rows = await session.execute(
        select(Message.id, Account.provider)
        .join(Account, Message.account_id == Account.id)
        .where(Message.id.in_(message_ids), Account.user_id == user_id)
    )
    by_provider: dict[str, list[uuid.UUID]] = {}
    for message_id, provider in rows.all():
        by_provider.setdefault(provider, []).append(message_id)
    updated: list[Message] = []
    for provider, ids in by_provider.items():
        updated += await engine_for(provider).apply_action(
            session, user_id, op, ids, settings, until, label_id, from_label_id  # type: ignore[arg-type]
        )
    return updated


async def wake_snoozed(settings: Settings) -> int:
    return await gmail.wake_snoozed(settings) + await folder_sync.wake_snoozed(settings)


async def account_folders(account: Account, settings: Settings) -> list[dict[str, Any]]:
    return await engine_for(account.provider).account_folders(account, settings)


async def folder_page(
    account: Account, folder: str, page_token: str | None, limit: int, settings: Settings
) -> tuple[list[Message], str | None]:
    return await engine_for(account.provider).folder_page(account, folder, page_token, limit, settings)


async def user_labels(account: Account, settings: Settings) -> list[dict[str, str]]:
    return await engine_for(account.provider).user_labels(account, settings)


async def create_folder(account: Account, name: str, parent_id: str | None, settings: Settings) -> None:
    """Gmail nests labels by path ("Work/Clients"); Outlook and iCloud make the folder inside its parent."""
    if account.provider != "gmail":
        await folder_sync.create_folder(account, name, parent_id, settings)
        return
    parent_path = None
    if parent_id:
        current = await gmail.account_folders(account, settings)
        parent = next((folder for folder in current if folder["id"] == parent_id), None)
        if parent is None:
            raise FolderNotFound(parent_id)
        parent_path = parent["path"]
    await gmail.create_folder(account, name, parent_path, settings)


async def rename_folder(account: Account, folder_id: str, name: str, settings: Settings) -> None:
    await engine_for(account.provider).rename_folder(account, folder_id, name, settings)


async def delete_folder(account: Account, folder_id: str, settings: Settings) -> None:
    await engine_for(account.provider).delete_folder(account, folder_id, settings)


async def message_body(session: AsyncSession, message: Message, account: Account, settings: Settings) -> Body:
    return await engine_for(account.provider).message_body(session, message, account, settings)


async def send(account: Account, outgoing: Outgoing, settings: Settings) -> str:
    return await engine_for(account.provider).send(account, outgoing, settings)


async def save_draft(account: Account, outgoing: Outgoing, draft_id: str | None, settings: Settings) -> str:
    """Writes the draft to the provider's Drafts, replacing `draft_id` if given; returns the new ID."""
    return await engine_for(account.provider).save_draft(account, outgoing, draft_id, settings)


async def delete_draft(account: Account, draft_id: str, settings: Settings) -> None:
    await engine_for(account.provider).delete_draft(account, draft_id, settings)
