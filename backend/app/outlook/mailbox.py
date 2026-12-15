"""Outlook.com as a folder mailbox for the shared engine (app/folder_sync.py), over Microsoft Graph.

Inbox sync uses Graph's delta query on the Inbox: the first round pulls the newest
INITIAL_SYNC_LIMIT messages (by a receivedDateTime cutoff), later rounds only what changed.
"""

import re
import time
import uuid
from datetime import datetime
from email.message import EmailMessage
from typing import Any

from ..mail_auth import authentication

from ..common import gather, http_client, token_getter
from ..config import Settings
from ..gmail.parse import INLINE_IMAGE_BUDGET, Body, RowFields
from ..models import Account
from ..remote import InboxChanges, Remote, RemoteFolder
from . import oauth
from .graph import DeltaExpired, FakeGraphClient, Graph, GraphClient

# Graph's well-known folder names by our role. "hidden" ones never show in the app.
ROLE_FOLDERS = {
    "inbox": "inbox",
    "sent": "sentitems",
    "drafts": "drafts",
    "archive": "archive",
    "junk": "junkemail",
    "trash": "deleteditems",
}
HIDDEN_FOLDERS = ["outbox", "conversationhistory", "scheduled", "syncissues", "searchfolders"]
CACHE_SECONDS = 600
# Roles (and hidden folder IDs) per account; they don't change, so a few minutes' cache is plenty.
_roles_cache: dict[uuid.UUID, tuple[float, dict[str, str], set[str]]] = {}


def _address(item: dict[str, Any] | None) -> dict[str, str]:
    email = (item or {}).get("emailAddress") or {}
    return {"name": (email.get("name") or "").strip(), "email": (email.get("address") or "").strip()}


def _time(value: str) -> datetime:
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def remote(item: dict[str, Any]) -> Remote:
    fields = None
    if "receivedDateTime" in item and "subject" in item:
        sender = _address(item.get("from"))
        fields = RowFields(
            thread_id=item.get("conversationId") or item["id"],
            label_ids=[],
            from_name=sender["name"] or sender["email"],
            from_email=sender["email"],
            to=[_address(r) for r in item.get("toRecipients") or [] if _address(r)["email"]],
            cc=[_address(r) for r in item.get("ccRecipients") or [] if _address(r)["email"]],
            subject=(item.get("subject") or "").strip(),
            snippet=(item.get("bodyPreview") or "").strip(),
            received_at=_time(item["receivedDateTime"]),
            has_attachments=bool(item.get("hasAttachments")),
            rfc_message_id=item.get("internetMessageId"),
            references=None,
            list_unsubscribe=None,
            list_unsubscribe_post=None,
        )
    return Remote(
        provider_id=item["id"],
        folder_id=item.get("parentFolderId", ""),
        is_read=bool(item.get("isRead")),
        is_flagged=(item.get("flag") or {}).get("flagStatus") == "flagged",
        fields=fields,
    )


class OutlookMailbox:
    service = "Outlook"

    def __init__(self, account_id: uuid.UUID, graph: Graph):
        self.account_id = account_id
        self.graph = graph

    @classmethod
    def for_account(cls, account: Account, settings: Settings) -> "OutlookMailbox":
        if settings.fake("outlook"):
            return cls(account.id, FakeGraphClient(account.email))
        refresh = lambda refresh_token: oauth.refresh(http_client(), settings, refresh_token)  # noqa: E731
        return cls(account.id, GraphClient(http_client(), token_getter(account.id, refresh)))

    async def _load_roles(self) -> tuple[dict[str, str], set[str]]:
        cached = _roles_cache.get(self.account_id)
        if cached and time.monotonic() - cached[0] < CACHE_SECONDS:
            return cached[1], cached[2]
        found = await gather([*ROLE_FOLDERS.values(), *HIDDEN_FOLDERS], self.graph.well_known)
        roles = {role: found[name]["id"] for role, name in ROLE_FOLDERS.items() if found.get(name)}
        hidden = {found[name]["id"] for name in HIDDEN_FOLDERS if found.get(name)}
        _roles_cache[self.account_id] = (time.monotonic(), roles, hidden)
        return roles, hidden

    async def roles(self) -> dict[str, str]:
        return (await self._load_roles())[0]

    async def folders(self) -> list[RemoteFolder]:
        roles, hidden = await self._load_roles()
        role_of = {folder_id: role for role, folder_id in roles.items()}
        result: list[RemoteFolder] = []
        pending: list[str | None] = [None]
        while pending:
            parent = pending.pop()
            for item in await self.graph.list_folders(parent):
                folder_id = item["id"]
                if folder_id in hidden:
                    continue
                result.append(RemoteFolder(
                    id=folder_id,
                    name=item.get("displayName", ""),
                    parent_id=item.get("parentFolderId") if parent else None,
                    role=role_of.get(folder_id),
                    unread=item.get("unreadItemCount"),
                    total=item.get("totalItemCount"),
                ))
                # Deleted Items keeps deleted folders; they aren't destinations.
                if item.get("childFolderCount") and role_of.get(folder_id) != "trash":
                    pending.append(folder_id)
        return result

    async def sync_inbox(self, state: dict[str, Any], known: set[str], limit: int) -> InboxChanges:
        roles = await self.roles()
        inbox = roles["inbox"]
        link = state.get("delta")
        items: list[dict[str, Any]] | None = None
        if link:
            try:
                items, link = await self.graph.delta(inbox, link, None)
            except DeltaExpired:
                items = None
        full = items is None
        if full:
            since = await self.graph.nth_received(inbox, limit)
            items, link = await self.graph.delta(inbox, None, since)
        upserts: list[Remote] = []
        gone: list[str] = []
        for item in items or []:
            if "@removed" in item:
                gone.append(item["id"])
            else:
                upserts.append(remote(item))
        if full:
            # Starting over: whatever we show from the inbox and didn't hear about has left it.
            present = {r.provider_id for r in upserts}
            gone += [provider_id for provider_id in known if provider_id not in present]
        return InboxChanges(upserts=upserts, gone=gone, state={**state, "delta": link})

    async def page(self, folder_id: str | None, token: str | None, limit: int) -> tuple[list[Remote], str | None]:
        items, next_url = await self.graph.messages(folder_id, token, limit)
        return [remote(item) for item in items], next_url

    async def set_read(self, provider_ids: list[str], read: bool) -> None:
        await gather(provider_ids, lambda pid: self.graph.patch_message(pid, {"isRead": read}))

    async def set_flagged(self, provider_ids: list[str], flagged: bool) -> None:
        status = "flagged" if flagged else "notFlagged"
        await gather(provider_ids, lambda pid: self.graph.patch_message(pid, {"flag": {"flagStatus": status}}))

    async def move(self, provider_ids: list[str], folder_id: str) -> dict[str, str]:
        moved = await gather(provider_ids, lambda pid: self.graph.move(pid, folder_id))
        return {pid: (item or {}).get("id", pid) for pid, item in moved.items()}

    def _forget_folders(self) -> None:
        _roles_cache.pop(self.account_id, None)

    async def create_folder(self, name: str, parent_id: str | None) -> str:
        folder = await self.graph.create_folder(name, parent_id)
        self._forget_folders()
        return folder["id"]

    async def rename_folder(self, folder_id: str, name: str) -> None:
        await self.graph.rename_folder(folder_id, name)

    async def delete_folder(self, folder_id: str) -> None:
        await self.graph.delete_folder(folder_id)

    async def body(self, provider_id: str) -> tuple[Body, dict[str, str]]:
        data = await self.graph.message_body(provider_id)
        content = (data.get("body") or {}).get("content")
        is_html = (data.get("body") or {}).get("contentType", "").lower() == "html"
        html, text = (content, None) if is_html else (None, content)
        if html and "cid:" in html.lower():
            html = await self._inline_images(provider_id, html)
        headers: dict[str, str] = {}
        for header in data.get("internetMessageHeaders") or []:
            headers.setdefault(header["name"].lower(), header["value"])
        checks = authentication("outlook", ((h["name"], h["value"]) for h in (data.get("internetMessageHeaders") or [])))
        return Body(html=html, text=text, authentication=checks), headers

    async def _inline_images(self, provider_id: str, html: str) -> str:
        budget = INLINE_IMAGE_BUDGET
        for attachment in await self.graph.inline_attachments(provider_id):
            cid = (attachment.get("contentId") or "").strip("<>")
            data = attachment.get("contentBytes")
            if not cid or not data or f"cid:{cid}".lower() not in html.lower():
                continue
            size = len(data) * 3 // 4
            if size > budget:
                continue
            budget -= size
            uri = f"data:{attachment.get('contentType') or 'image/png'};base64,{data}"
            html = re.sub(rf"cid:{re.escape(cid)}", uri, html, flags=re.IGNORECASE)
        return html

    async def send(self, mime: EmailMessage) -> None:
        await self.graph.send_mime(bytes(mime))

    async def save_draft(self, mime: EmailMessage) -> str:
        return await self.graph.create_draft_mime(bytes(mime))

    async def delete_draft(self, draft_id: str) -> None:
        await self.graph.delete_message(draft_id)

