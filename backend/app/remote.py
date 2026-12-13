"""What Outlook and iCloud adapters hand the folder engine (folder_sync).

Both keep every email in exactly one folder, with a read state and a flag. Gmail is different (labels)
and keeps its own engine in app/gmail.
"""

from dataclasses import dataclass, field
from email.message import EmailMessage
from typing import Any, Protocol

from .gmail.parse import Body, RowFields


@dataclass
class Remote:
    """One message as the provider has it. `fields` is None when only its place and flags were read."""

    provider_id: str
    folder_id: str
    is_read: bool
    is_flagged: bool
    fields: RowFields | None = None


@dataclass
class RemoteFolder:
    """`role` is set for the provider's system folders (inbox, sent, drafts, archive, junk, trash, or
    "hidden" for ones the app never shows, like Outbox)."""

    id: str
    name: str
    parent_id: str | None
    role: str | None = None
    unread: int | None = None
    total: int | None = None


@dataclass
class InboxChanges:
    upserts: list[Remote]
    # Messages no longer in the inbox (moved or deleted elsewhere).
    gone: list[str]
    state: dict[str, Any] = field(default_factory=dict)


class Mailbox(Protocol):
    """One connected Outlook or iCloud mailbox. Folder IDs are the provider's (Graph folder IDs, IMAP
    mailbox names)."""

    service: str

    async def roles(self) -> dict[str, str]:
        """System folder IDs by role: inbox, sent, drafts, junk, trash, and archive when it exists."""
        ...

    async def folders(self) -> list[RemoteFolder]: ...

    async def sync_inbox(self, state: dict[str, Any], known: set[str], limit: int) -> InboxChanges:
        """Changes to the inbox since `state` (empty: the newest `limit` messages). `known` holds the
        provider IDs we already show from the inbox."""
        ...

    async def page(self, folder_id: str | None, token: str | None, limit: int) -> tuple[list[Remote], str | None]:
        """One page of a folder, newest first, with metadata. `folder_id` None: flagged mail."""
        ...

    async def set_read(self, provider_ids: list[str], read: bool) -> None: ...

    async def set_flagged(self, provider_ids: list[str], flagged: bool) -> None: ...

    async def move(self, provider_ids: list[str], folder_id: str) -> dict[str, str]:
        """Moves the messages; returns each one's ID after the move (iCloud's change)."""
        ...

    async def create_folder(self, name: str, parent_id: str | None) -> str: ...

    async def rename_folder(self, folder_id: str, name: str) -> None: ...

    async def delete_folder(self, folder_id: str) -> None: ...

    async def body(self, provider_id: str) -> tuple[Body, dict[str, str]]:
        """The body as sent, and the headers the row keeps (list-unsubscribe, references…)."""
        ...

    async def send(self, mime: EmailMessage) -> None: ...

    async def save_draft(self, mime: EmailMessage) -> str:
        """Files the message in Drafts; returns an ID `delete_draft` takes."""
        ...

    async def delete_draft(self, draft_id: str) -> None: ...
