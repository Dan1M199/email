"""JSON the app sees. snake_case on the wire; the app's decoder converts."""

import uuid
from datetime import datetime
from typing import Any, Literal

from pydantic import BaseModel, Field

from .models import Account, Message


class TokenOut(BaseModel):
    token: str
    expires_at: datetime


class AppleSignIn(BaseModel):
    identity_token: str


class DevSignIn(BaseModel):
    code: str


class AccountOut(BaseModel):
    id: uuid.UUID
    provider: str
    email: str
    label: str
    nickname: str | None
    status: str
    last_sync_at: datetime | None

    @classmethod
    def of(cls, account: Account) -> "AccountOut":
        return cls(
            id=account.id,
            provider=account.provider,
            email=account.email,
            label=account.label,
            nickname=account.nickname,
            status=account.status,
            last_sync_at=account.last_sync_at,
        )


class Address(BaseModel):
    name: str
    email: str


class MessageOut(BaseModel):
    id: uuid.UUID
    account_id: uuid.UUID
    provider: str
    thread_id: str
    from_name: str
    from_email: str
    to: list[Address]
    cc: list[Address]
    subject: str
    snippet: str
    received_at: datetime
    is_read: bool
    is_pinned: bool
    has_attachments: bool
    snoozed_until: datetime | None
    has_list_unsubscribe: bool
    # False for mail shown from another folder (Sent, Archive, a label…).
    in_inbox: bool
    # SPEC A3 classification; null until M5.
    classification: dict[str, Any] | None

    @classmethod
    def of(cls, message: Message, provider: str) -> "MessageOut":
        return cls(
            id=message.id,
            account_id=message.account_id,
            provider=provider,
            thread_id=message.thread_id,
            from_name=message.from_name,
            from_email=message.from_email,
            to=[Address(**item) for item in message.to or []],
            cc=[Address(**item) for item in message.cc or []],
            subject=message.subject,
            snippet=message.snippet,
            received_at=message.received_at,
            is_read=message.is_read,
            is_pinned=message.is_pinned,
            has_attachments=message.has_attachments,
            snoozed_until=message.snoozed_until,
            has_list_unsubscribe=bool(message.list_unsubscribe),
            in_inbox=message.in_inbox,
            classification=message.classification,
        )


class SyncOut(BaseModel):
    """Everything that changed after `since`. Apply `messages` (upserts) and `removed`, then ask again
    with `cursor` while `has_more`. Accounts come whole; drop mail from accounts not listed."""

    cursor: int
    has_more: bool
    accounts: list[AccountOut]
    messages: list[MessageOut]
    removed: list[uuid.UUID]


class ConnectIn(BaseModel):
    login_hint: str | None = None


class ConnectICloudIn(BaseModel):
    """The iCloud Mail address and an app-specific password (appleid.apple.com), sent once."""

    email: str = Field(min_length=3, max_length=320)
    password: str = Field(min_length=1, max_length=64)


class ConnectOut(BaseModel):
    auth_url: str
    callback_scheme: str


class LabelOut(BaseModel):
    id: str
    name: str


class AccountPatch(BaseModel):
    """Empty or null nickname clears it."""

    nickname: str | None = Field(default=None, max_length=64)


class FolderOut(BaseModel):
    """A folder in the switcher. System folders use their role as `id`; the account's own folders use the
    provider's ID (Gmail label ID, Outlook folder ID, iCloud's encoded mailbox name).
    `unread` / `total` are null when the provider can't count the folder cheaply (Archive)."""

    id: str
    role: Literal["inbox", "starred", "snoozed", "sent", "drafts", "archive", "junk", "trash"] | None
    name: str
    path: str
    parent_id: str | None
    unread: int | None
    total: int | None


class FolderIn(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    parent_id: str | None = None


class FolderRename(BaseModel):
    name: str = Field(min_length=1, max_length=200)


class FolderPageOut(BaseModel):
    """Newest first. Pass `cursor` back for the next page; null when there's nothing more."""

    messages: list[MessageOut]
    cursor: str | None


class BodyOut(BaseModel):
    html: str | None
    text: str | None


class ActionIn(BaseModel):
    op: Literal["archive", "unarchive", "trash", "untrash", "read", "unread", "pin", "unpin", "snooze", "unsnooze", "move", "unmove"]
    ids: list[uuid.UUID] = Field(min_length=1, max_length=5000)
    until: datetime | None = None
    label_id: str | None = None
    # move / unmove: the folder the mail leaves (default INBOX). TRASH, SPAM and INBOX are allowed;
    # label_id may also be ARCHIVE (no destination label).
    from_label_id: str | None = None


class ActionOut(BaseModel):
    messages: list[MessageOut]


class SendIn(BaseModel):
    account_id: uuid.UUID
    to: list[str] = Field(min_length=1)
    cc: list[str] = []
    subject: str
    body: str
    reply_to_id: uuid.UUID | None = None


class SendOut(BaseModel):
    id: str
