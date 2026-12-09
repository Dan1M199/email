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
    status: str
    last_sync_at: datetime | None

    @classmethod
    def of(cls, account: Account) -> "AccountOut":
        return cls(
            id=account.id,
            provider=account.provider,
            email=account.email,
            label=account.label,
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


class ConnectOut(BaseModel):
    auth_url: str
    callback_scheme: str


class LabelOut(BaseModel):
    id: str
    name: str


class BodyOut(BaseModel):
    html: str | None
    text: str | None


class ActionIn(BaseModel):
    op: Literal["archive", "unarchive", "trash", "untrash", "read", "unread", "pin", "unpin", "snooze", "unsnooze", "move", "unmove"]
    ids: list[uuid.UUID] = Field(min_length=1, max_length=5000)
    until: datetime | None = None
    label_id: str | None = None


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
