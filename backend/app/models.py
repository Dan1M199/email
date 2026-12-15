"""Postgres schema (SPEC A4, server side). Message bodies and provider tokens are stored encrypted."""

import uuid
from datetime import datetime, timezone
from typing import Any

from sqlalchemy import (
    JSON,
    BigInteger,
    Boolean,
    DateTime,
    ForeignKey,
    Index,
    LargeBinary,
    Sequence,
    String,
    Text,
    UniqueConstraint,
    event,
    func,
    inspect,
    select,
)
from sqlalchemy.dialects.postgresql import ARRAY
from sqlalchemy.orm import DeclarativeBase, Mapped, Session, mapped_column, relationship

# Every message change takes the next number, so the app can ask for "everything after N" (/v1/sync).
change_seq = Sequence("change_seq")


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class Base(DeclarativeBase):
    type_annotation_map = {datetime: DateTime(timezone=True)}


class User(Base):
    __tablename__ = "users"

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    apple_sub: Mapped[str | None] = mapped_column(String(255), unique=True)
    created_at: Mapped[datetime] = mapped_column(default=utcnow)

    accounts: Mapped[list["Account"]] = relationship(back_populates="user", cascade="all, delete-orphan")


class Account(Base):
    __tablename__ = "accounts"
    __table_args__ = (UniqueConstraint("user_id", "provider", "email"),)

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    provider: Mapped[str] = mapped_column(String(16))  # gmail | icloud | outlook
    email: Mapped[str] = mapped_column(String(320))
    label: Mapped[str] = mapped_column(String(64), default="Personal")
    # The owner's own name for the account ("Work"), shown instead of the provider name. Null: none set.
    nickname: Mapped[str | None] = mapped_column(String(64))
    status: Mapped[str] = mapped_column(String(16), default="ok")  # ok | needs_reauth
    # Gmail: the history ID the next incremental sync starts from. Null until the first sync finishes.
    history_id: Mapped[int | None] = mapped_column(BigInteger)
    watch_expires_at: Mapped[datetime | None]
    last_sync_at: Mapped[datetime | None]
    # Gmail: our snooze label. Outlook and iCloud: our snooze folder.
    snooze_label_id: Mapped[str | None] = mapped_column(Text)
    # Outlook and iCloud: where the next sync starts (Graph delta link; IMAP UIDVALIDITY and UIDNEXT)
    # and what the provider calls its system folders. Null until the first sync finishes.
    sync_state: Mapped[dict[str, Any] | None] = mapped_column(JSON)
    created_at: Mapped[datetime] = mapped_column(default=utcnow)

    user: Mapped[User] = relationship(back_populates="accounts")
    token: Mapped["ProviderToken | None"] = relationship(cascade="all, delete-orphan", uselist=False)


class ProviderToken(Base):
    """The token vault. Never returned by any endpoint."""

    __tablename__ = "provider_tokens"

    account_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id", ondelete="CASCADE"), primary_key=True)
    refresh_token: Mapped[bytes] = mapped_column(LargeBinary)
    access_token: Mapped[bytes | None] = mapped_column(LargeBinary)
    access_expires_at: Mapped[datetime | None]
    scope: Mapped[str] = mapped_column(Text, default="")
    updated_at: Mapped[datetime] = mapped_column(default=utcnow, onupdate=utcnow)


class OAuthState(Base):
    """One pending provider sign-in (CSRF state + PKCE verifier), valid for 10 minutes."""

    __tablename__ = "oauth_states"

    state: Mapped[str] = mapped_column(String(128), primary_key=True)
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"))
    provider: Mapped[str] = mapped_column(String(16))
    code_verifier: Mapped[str] = mapped_column(String(128))
    created_at: Mapped[datetime] = mapped_column(default=utcnow)


class Message(Base):
    __tablename__ = "messages"
    __table_args__ = (
        UniqueConstraint("account_id", "provider_id"),
        Index("ix_messages_account_seq", "account_id", "change_seq"),
        Index("ix_messages_snoozed", "snoozed_until", postgresql_where="snoozed_until IS NOT NULL"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    account_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id", ondelete="CASCADE"))
    # Gmail and Outlook: the provider's message ID (Outlook's immutable ID). iCloud: "mailbox:uidvalidity:uid",
    # which changes when the mail moves; we follow it on our own moves.
    provider_id: Mapped[str] = mapped_column(Text)
    thread_id: Mapped[str] = mapped_column(String(128), default="")
    rfc_message_id: Mapped[str | None] = mapped_column(Text)
    references: Mapped[str | None] = mapped_column(Text)

    from_name: Mapped[str] = mapped_column(Text, default="")
    from_email: Mapped[str] = mapped_column(Text, default="")
    to: Mapped[list[dict[str, str]]] = mapped_column(JSON, default=list)
    cc: Mapped[list[dict[str, str]]] = mapped_column(JSON, default=list)
    subject: Mapped[str] = mapped_column(Text, default="")
    snippet: Mapped[str] = mapped_column(Text, default="")
    received_at: Mapped[datetime] = mapped_column(default=utcnow)

    label_ids: Mapped[list[str]] = mapped_column(JSON, default=list)
    is_read: Mapped[bool] = mapped_column(Boolean, default=False)
    is_pinned: Mapped[bool] = mapped_column(Boolean, default=False)
    in_inbox: Mapped[bool] = mapped_column(Boolean, default=True)
    is_trashed: Mapped[bool] = mapped_column(Boolean, default=False)
    # Deleted at the provider (or no longer visible to us): the app drops it.
    gone: Mapped[bool] = mapped_column(Boolean, default=False)
    snoozed_until: Mapped[datetime | None]

    has_attachments: Mapped[bool] = mapped_column(Boolean, default=False)
    list_unsubscribe: Mapped[str | None] = mapped_column(Text)
    list_unsubscribe_post: Mapped[str | None] = mapped_column(Text)

    # Encrypted (crypto.encrypt); fetched on first open.
    authentication: Mapped[dict[str, str] | None] = mapped_column(JSON)
    body_html: Mapped[bytes | None] = mapped_column(LargeBinary)
    body_text: Mapped[bytes | None] = mapped_column(LargeBinary)
    body_fetched_at: Mapped[datetime | None]

    # SPEC A3 classification JSON. Filled in M5.
    classification: Mapped[dict[str, Any] | None] = mapped_column(JSON)

    change_seq: Mapped[int] = mapped_column(BigInteger, change_seq, server_default=change_seq.next_value())

    @property
    def is_visible(self) -> bool:
        """Shown in the app: in the inbox, or snoozed and waiting to come back."""
        if self.gone or self.is_trashed:
            return False
        return self.in_inbox or self.snoozed_until is not None

    def apply_labels(self, label_ids: list[str]) -> None:
        self.label_ids = sorted(set(label_ids))
        self.in_inbox = "INBOX" in label_ids
        self.is_read = "UNREAD" not in label_ids
        self.is_pinned = "STARRED" in label_ids
        self.is_trashed = "TRASH" in label_ids or "SPAM" in label_ids


# Columns the app sees. Changing anything else (e.g. caching the body) doesn't resend the row.
SYNCED_COLUMNS = (
    "thread_id", "from_name", "from_email", "to", "cc", "subject", "snippet", "received_at", "is_read",
    "is_pinned", "in_inbox", "is_trashed", "gone", "snoozed_until", "has_attachments", "list_unsubscribe",
    "classification",
)
# Held from the first change number until commit, so numbers become visible in order and a reader's
# cursor can never skip past a write that commits later.
CHANGE_LOCK_KEY = 0x6D61696C  # "mail"


@event.listens_for(Session, "before_flush")
def _bump_change_seq(session: Session, _context: Any, _instances: Any) -> None:
    """Gives every new or changed message the next change number, so /v1/sync never misses an edit."""
    new = [obj for obj in session.new if isinstance(obj, Message)]
    changed = [
        obj for obj in session.dirty
        if isinstance(obj, Message)
        and any(inspect(obj).attrs[name].history.has_changes() for name in SYNCED_COLUMNS)
    ]
    if not new and not changed:
        return
    connection = session.connection()
    connection.execute(select(func.pg_advisory_xact_lock(CHANGE_LOCK_KEY)))
    for message in changed:
        message.change_seq = connection.execute(select(change_seq.next_value())).scalar_one()


__all__ = ["Account", "Base", "Message", "OAuthState", "ProviderToken", "User", "change_seq", "utcnow"]


class PushDevice(Base):
    __tablename__ = "push_devices"
    id: Mapped[uuid.UUID] = mapped_column(primary_key=True)
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    token: Mapped[str] = mapped_column(String(256), unique=True)
    environment: Mapped[str] = mapped_column(String(16))
    secret: Mapped[bytes] = mapped_column(LargeBinary)
    preferences: Mapped[dict[str, Any]] = mapped_column(JSON)
    created_at: Mapped[datetime] = mapped_column(default=utcnow)
    cursor: Mapped[int] = mapped_column(BigInteger, default=0)


class PushDelivery(Base):
    __tablename__ = "push_deliveries"
    device_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("push_devices.id", ondelete="CASCADE"), primary_key=True)
    # No FK: retain identifiers long enough to retract alerts after a provider disconnect.
    message_id: Mapped[uuid.UUID] = mapped_column(primary_key=True)
    removed: Mapped[bool] = mapped_column(default=False)


class AskChunk(Base):
    """Searchable term fingerprints only. The body stays in the encrypted message cache."""
    __tablename__ = "ask_chunks"
    message_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("messages.id", ondelete="CASCADE"), primary_key=True)
    ordinal: Mapped[int] = mapped_column(primary_key=True)
    terms: Mapped[list[int]] = mapped_column(ARRAY(BigInteger))
    __table_args__ = (Index("ix_ask_terms", "terms", postgresql_using="gin"),)


class AIUsage(Base):
    __tablename__ = "ai_usage"
    id: Mapped[int] = mapped_column(BigInteger, primary_key=True)
    created_at: Mapped[datetime] = mapped_column(default=utcnow, index=True)
    feature: Mapped[str] = mapped_column(String(32))
    model: Mapped[str] = mapped_column(String(128))
    input_tokens: Mapped[int]
    output_tokens: Mapped[int]
