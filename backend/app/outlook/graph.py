"""Microsoft Graph mail calls for one Outlook.com mailbox, and an in-memory fake with the same surface.

Message IDs are Graph's *immutable* IDs (`Prefer: IdType="ImmutableId"`), so an email keeps its ID when
it moves between folders.
"""

import asyncio
import base64
import itertools
import random
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from typing import Any, Protocol

import httpx

from ..common import FolderExists, ProviderError, ReauthRequired

API = "https://graph.microsoft.com/v1.0/me"
# Everything a list row needs (headers come with the body).
MESSAGE_FIELDS = (
    "id,conversationId,internetMessageId,subject,bodyPreview,from,toRecipients,ccRecipients,"
    "receivedDateTime,isRead,flag,hasAttachments,parentFolderId"
)
FOLDER_FIELDS = "id,displayName,parentFolderId,childFolderCount,unreadItemCount,totalItemCount"
PAGE_SIZE = 100


class GraphError(ProviderError):
    service = "Outlook"


class DeltaExpired(Exception):
    """The stored delta link is no longer valid; start the inbox over."""


class Graph(Protocol):
    async def me(self) -> dict[str, Any]: ...
    async def well_known(self, name: str) -> dict[str, Any] | None: ...
    async def list_folders(self, parent_id: str | None) -> list[dict[str, Any]]: ...
    async def messages(
        self, folder_id: str | None, next_url: str | None, limit: int
    ) -> tuple[list[dict[str, Any]], str | None]: ...
    async def nth_received(self, folder_id: str, n: int) -> str | None: ...
    async def delta(self, folder_id: str, link: str | None, since: str | None) -> tuple[list[dict[str, Any]], str]: ...
    async def patch_message(self, message_id: str, body: dict[str, Any]) -> None: ...
    async def move(self, message_id: str, destination_id: str) -> dict[str, Any] | None: ...
    async def create_folder(self, name: str, parent_id: str | None) -> dict[str, Any]: ...
    async def rename_folder(self, folder_id: str, name: str) -> None: ...
    async def delete_folder(self, folder_id: str) -> None: ...
    async def message_body(self, message_id: str) -> dict[str, Any]: ...
    async def inline_attachments(self, message_id: str) -> list[dict[str, Any]]: ...
    async def send_mime(self, raw: bytes) -> None: ...
    async def create_draft_mime(self, raw: bytes) -> str: ...
    async def delete_message(self, message_id: str) -> None: ...


# MARK: - Graph


class GraphClient:
    """`get_token(force_refresh)` comes from the vault (common.token_getter) and may raise ReauthRequired."""

    def __init__(self, http: httpx.AsyncClient, get_token: Callable[[bool], Awaitable[str]]):
        self._http = http
        self._get_token = get_token

    async def _request(
        self, method: str, url: str, *, prefer: list[str] | None = None, headers: dict[str, str] | None = None, **kwargs: Any
    ) -> httpx.Response:
        if not url.startswith("https://"):
            url = f"{API}{url}"
        refreshed = False
        response: httpx.Response | None = None
        for attempt in range(5):
            token = await self._get_token(refreshed)
            all_headers = {"Authorization": f"Bearer {token}", "Prefer": ", ".join(['IdType="ImmutableId"', *(prefer or [])])}
            all_headers.update(headers or {})
            response = await self._http.request(method, url, headers=all_headers, timeout=30, **kwargs)
            if response.status_code == 401 and not refreshed:
                refreshed = True
                continue
            if response.status_code == 401:
                raise ReauthRequired(response.text)
            if response.status_code in (429, 500, 502, 503, 504) and attempt < 4:
                retry_after = response.headers.get("Retry-After", "")
                delay = float(retry_after) if retry_after.isdigit() else 0.5 * 2**attempt
                await asyncio.sleep(min(delay, 30) + random.random() * 0.5)
                continue
            return response
        assert response is not None
        return response

    async def _json(self, method: str, url: str, **kwargs: Any) -> dict[str, Any]:
        response = await self._request(method, url, **kwargs)
        if response.status_code >= 400:
            raise GraphError(f"{method} {url[:120]}: {response.status_code} {response.text[:300]}")
        return response.json() if response.content else {}

    async def me(self) -> dict[str, Any]:
        return await self._json("GET", "", params={"$select": "mail,userPrincipalName"})

    async def well_known(self, name: str) -> dict[str, Any] | None:
        response = await self._request("GET", f"/mailFolders/{name}", params={"$select": FOLDER_FIELDS})
        if response.status_code in (400, 404):
            return None
        if response.status_code >= 400:
            raise GraphError(f"folder {name}: {response.status_code}")
        return response.json()

    async def list_folders(self, parent_id: str | None) -> list[dict[str, Any]]:
        url = f"/mailFolders/{parent_id}/childFolders" if parent_id else "/mailFolders"
        params: dict[str, Any] | None = {"$select": FOLDER_FIELDS, "$top": 250, "includeHiddenFolders": "false"}
        folders: list[dict[str, Any]] = []
        while url:
            data = await self._json("GET", url, params=params)
            folders += data.get("value", [])
            url, params = data.get("@odata.nextLink", ""), None
        return folders

    async def messages(
        self, folder_id: str | None, next_url: str | None, limit: int
    ) -> tuple[list[dict[str, Any]], str | None]:
        """A folder newest first, or (folder_id None) flagged mail anywhere."""
        if next_url:
            data = await self._json("GET", next_url)
        elif folder_id is None:
            # Graph wants the sort property first in the filter when both are used.
            data = await self._json("GET", "/messages", params={
                "$select": MESSAGE_FIELDS, "$top": limit, "$orderby": "receivedDateTime desc",
                "$filter": "receivedDateTime ge 1900-01-01T00:00:00Z and flag/flagStatus eq 'flagged'",
            })
        else:
            data = await self._json("GET", f"/mailFolders/{folder_id}/messages", params={
                "$select": MESSAGE_FIELDS, "$top": limit, "$orderby": "receivedDateTime desc",
            })
        return data.get("value", []), data.get("@odata.nextLink")

    async def nth_received(self, folder_id: str, n: int) -> str | None:
        data = await self._json("GET", f"/mailFolders/{folder_id}/messages", params={
            "$select": "receivedDateTime", "$top": 1, "$skip": n - 1, "$orderby": "receivedDateTime desc",
        })
        values = data.get("value", [])
        return values[0]["receivedDateTime"] if values else None

    async def delta(self, folder_id: str, link: str | None, since: str | None) -> tuple[list[dict[str, Any]], str]:
        """Every change since `link` (None: the whole folder, from `since` on), and the next delta link."""
        if link:
            url, params = link, None
        else:
            url = f"/mailFolders/{folder_id}/messages/delta"
            params = {"$select": MESSAGE_FIELDS}
            if since:
                params["$filter"] = f"receivedDateTime ge {since}"
        items: list[dict[str, Any]] = []
        while True:
            response = await self._request("GET", url, params=params, prefer=[f"odata.maxpagesize={PAGE_SIZE}"])
            if response.status_code == 410 or (link and response.status_code in (400, 404)):
                raise DeltaExpired()
            if response.status_code >= 400:
                raise GraphError(f"delta: {response.status_code} {response.text[:300]}")
            data = response.json()
            items += data.get("value", [])
            if "@odata.deltaLink" in data:
                return items, data["@odata.deltaLink"]
            url, params = data["@odata.nextLink"], None

    async def patch_message(self, message_id: str, body: dict[str, Any]) -> None:
        response = await self._request("PATCH", f"/messages/{message_id}", json=body)
        if response.status_code >= 400 and response.status_code != 404:
            raise GraphError(f"update {message_id}: {response.status_code} {response.text[:200]}")

    async def move(self, message_id: str, destination_id: str) -> dict[str, Any] | None:
        response = await self._request("POST", f"/messages/{message_id}/move", json={"destinationId": destination_id})
        if response.status_code == 404:
            return None
        if response.status_code >= 400:
            raise GraphError(f"move {message_id}: {response.status_code} {response.text[:200]}")
        return response.json()

    async def create_folder(self, name: str, parent_id: str | None) -> dict[str, Any]:
        url = f"/mailFolders/{parent_id}/childFolders" if parent_id else "/mailFolders"
        response = await self._request("POST", url, json={"displayName": name})
        if response.status_code == 409:
            raise FolderExists(name)
        if response.status_code >= 400:
            raise GraphError(f"create folder: {response.status_code} {response.text[:200]}")
        return response.json()

    async def rename_folder(self, folder_id: str, name: str) -> None:
        response = await self._request("PATCH", f"/mailFolders/{folder_id}", json={"displayName": name})
        if response.status_code == 409:
            raise FolderExists(name)
        if response.status_code >= 400:
            raise GraphError(f"rename folder: {response.status_code} {response.text[:200]}")

    async def delete_folder(self, folder_id: str) -> None:
        response = await self._request("DELETE", f"/mailFolders/{folder_id}")
        if response.status_code >= 400 and response.status_code != 404:
            raise GraphError(f"delete folder: {response.status_code}")

    async def message_body(self, message_id: str) -> dict[str, Any]:
        return await self._json(
            "GET", f"/messages/{message_id}",
            params={"$select": "body,internetMessageHeaders"},
            prefer=['outlook.body-content-type="html"'],
        )

    async def inline_attachments(self, message_id: str) -> list[dict[str, Any]]:
        listed = await self._json(
            "GET", f"/messages/{message_id}/attachments", params={"$select": "id,isInline,contentType,size"}
        )
        result: list[dict[str, Any]] = []
        for item in listed.get("value", []):
            if item.get("isInline"):
                result.append(await self._json("GET", f"/messages/{message_id}/attachments/{item['id']}"))
        return result

    async def send_mime(self, raw: bytes) -> None:
        """sendMail takes the whole MIME message base64-encoded, so threading headers go as written."""
        response = await self._request(
            "POST", "/sendMail", content=base64.b64encode(raw), headers={"Content-Type": "text/plain"}
        )
        if response.status_code >= 400:
            raise GraphError(f"send: {response.status_code} {response.text[:300]}")

    async def create_draft_mime(self, raw: bytes) -> str:
        """POST /messages with a MIME body files it in Drafts."""
        response = await self._request(
            "POST", "/messages", content=base64.b64encode(raw), headers={"Content-Type": "text/plain"}
        )
        if response.status_code >= 400:
            raise GraphError(f"draft: {response.status_code} {response.text[:300]}")
        return response.json()["id"]

    async def delete_message(self, message_id: str) -> None:
        response = await self._request("DELETE", f"/messages/{message_id}")
        if response.status_code >= 400 and response.status_code != 404:
            raise GraphError(f"delete {message_id}: {response.status_code}")


# MARK: - Fake


WELL_KNOWN = {
    "inbox": "Inbox",
    "sentitems": "Sent Items",
    "drafts": "Drafts",
    "archive": "Archive",
    "junkemail": "Junk Email",
    "deleteditems": "Deleted Items",
    "outbox": "Outbox",
}
ROOT = "fake-root"


@dataclass
class FakeGraphMessage:
    id: str
    folder_id: str
    is_read: bool
    flagged: bool
    sender: tuple[str, str]
    subject: str
    preview: str
    received: datetime
    conversation_id: str
    internet_id: str
    html: str | None = None
    text: str | None = "Hello"
    headers: dict[str, str] = field(default_factory=dict)
    has_attachments: bool = False


class FakeOutlookBox:
    """One fake Outlook.com mailbox with a change log, so delta sync behaves like the real thing."""

    def __init__(self, email: str):
        self.email = email
        self.folders: dict[str, dict[str, Any]] = {}
        self.well_known: dict[str, str] = {}
        self.messages: dict[str, FakeGraphMessage] = {}
        self.log: list[tuple[int, str]] = []
        self.seq = 0
        self.sent: list[bytes] = []
        self.drafts: dict[str, bytes] = {}
        self._ids = itertools.count(1)
        for name, display in WELL_KNOWN.items():
            self.well_known[name] = self.add_folder(display, None)

    def add_folder(self, name: str, parent_id: str | None) -> str:
        folder_id = f"folder-{next(self._ids)}"
        self.folders[folder_id] = {"id": folder_id, "displayName": name, "parentFolderId": parent_id or ROOT}
        return folder_id

    def folder(self, name_or_id: str) -> str:
        return self.well_known.get(name_or_id, name_or_id)

    def _touch(self, message_id: str) -> None:
        self.seq += 1
        self.log.append((self.seq, message_id))

    def deliver(
        self,
        sender: str,
        subject: str,
        preview: str = "",
        *,
        folder: str = "inbox",
        unread: bool = True,
        flagged: bool = False,
        html: str | None = None,
        text: str | None = "Hello",
        list_unsubscribe: str | None = None,
        age_minutes: int | None = None,
    ) -> str:
        number = next(self._ids)
        name, _, address = sender.partition("<")
        message_id = f"msg-{number:05d}"
        headers = {"Message-ID": f"<{message_id}@outlook.fake>"}
        if list_unsubscribe:
            headers["List-Unsubscribe"] = list_unsubscribe
        received = datetime.now(timezone.utc) - timedelta(minutes=age_minutes if age_minutes is not None else 10_000 - number)
        self.messages[message_id] = FakeGraphMessage(
            id=message_id,
            folder_id=self.folder(folder),
            is_read=not unread,
            flagged=flagged,
            sender=(name.strip(), address.rstrip(">").strip() or name.strip()),
            subject=subject,
            preview=preview or subject,
            received=received,
            conversation_id=f"conv-{number}",
            internet_id=headers["Message-ID"],
            html=html,
            text=text,
            headers=headers,
        )
        self._touch(message_id)
        return message_id

    def move(self, message_id: str, folder: str) -> None:
        self.messages[message_id].folder_id = self.folder(folder)
        self._touch(message_id)

    def set_read(self, message_id: str, read: bool) -> None:
        self.messages[message_id].is_read = read
        self._touch(message_id)

    def set_flag(self, message_id: str, flagged: bool) -> None:
        self.messages[message_id].flagged = flagged
        self._touch(message_id)

    def delete(self, message_id: str) -> None:
        del self.messages[message_id]
        self._touch(message_id)

    def resource(self, message: FakeGraphMessage) -> dict[str, Any]:
        return {
            "id": message.id,
            "conversationId": message.conversation_id,
            "internetMessageId": message.internet_id,
            "subject": message.subject,
            "bodyPreview": message.preview,
            "from": {"emailAddress": {"name": message.sender[0], "address": message.sender[1]}},
            "toRecipients": [{"emailAddress": {"name": "", "address": self.email}}],
            "ccRecipients": [],
            "receivedDateTime": message.received.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "isRead": message.is_read,
            "flag": {"flagStatus": "flagged" if message.flagged else "notFlagged"},
            "hasAttachments": message.has_attachments,
            "parentFolderId": message.folder_id,
        }

    def folder_resource(self, folder_id: str) -> dict[str, Any]:
        members = [m for m in self.messages.values() if m.folder_id == folder_id]
        return {
            **self.folders[folder_id],
            "childFolderCount": sum(1 for f in self.folders.values() if f["parentFolderId"] == folder_id),
            "unreadItemCount": sum(1 for m in members if not m.is_read),
            "totalItemCount": len(members),
        }


class FakeGraphClient:
    boxes: dict[str, FakeOutlookBox] = {}

    def __init__(self, email: str):
        self.box = self.mailbox(email)

    @classmethod
    def mailbox(cls, email: str) -> FakeOutlookBox:
        if email not in cls.boxes:
            cls.boxes[email] = FakeOutlookBox(email)
        return cls.boxes[email]

    def _newest_first(self, messages: list[FakeGraphMessage]) -> list[FakeGraphMessage]:
        return sorted(messages, key=lambda m: m.received, reverse=True)

    async def me(self) -> dict[str, Any]:
        return {"mail": None, "userPrincipalName": self.box.email}

    async def well_known(self, name: str) -> dict[str, Any] | None:
        folder_id = self.box.well_known.get(name)
        return self.box.folder_resource(folder_id) if folder_id else None

    async def list_folders(self, parent_id: str | None) -> list[dict[str, Any]]:
        parent = parent_id or ROOT
        return [self.box.folder_resource(fid) for fid, f in self.box.folders.items() if f["parentFolderId"] == parent]

    async def messages(
        self, folder_id: str | None, next_url: str | None, limit: int
    ) -> tuple[list[dict[str, Any]], str | None]:
        if next_url:
            _, folder_id, start_text, limit_text = next_url.split("|")
            folder_id = folder_id or None
            start, limit = int(start_text), int(limit_text)
        else:
            start = 0
        if folder_id is not None and folder_id not in self.box.folders:
            raise GraphError("folder not found")
        matches = self._newest_first([
            m for m in self.box.messages.values()
            if (m.flagged if folder_id is None else m.folder_id == folder_id)
        ])
        page = matches[start:start + limit]
        more = start + limit < len(matches)
        return [self.box.resource(m) for m in page], f"fake|{folder_id or ''}|{start + limit}|{limit}" if more else None

    async def nth_received(self, folder_id: str, n: int) -> str | None:
        matches = self._newest_first([m for m in self.box.messages.values() if m.folder_id == folder_id])
        return matches[n - 1].received.strftime("%Y-%m-%dT%H:%M:%SZ") if len(matches) >= n else None

    async def delta(self, folder_id: str, link: str | None, since: str | None) -> tuple[list[dict[str, Any]], str]:
        if link is None:
            cutoff = datetime.fromisoformat(since.replace("Z", "+00:00")) if since else None
            items = [
                self.box.resource(m) for m in self.box.messages.values()
                if m.folder_id == folder_id and (cutoff is None or m.received >= cutoff)
            ]
            return items, f"fake-delta:{self.box.seq}"
        if not link.startswith("fake-delta:"):
            raise DeltaExpired()
        after = int(link.removeprefix("fake-delta:"))
        changed = list(dict.fromkeys(mid for seq, mid in self.box.log if seq > after))
        items: list[dict[str, Any]] = []
        for message_id in changed:
            message = self.box.messages.get(message_id)
            if message is not None and message.folder_id == folder_id:
                items.append(self.box.resource(message))
            else:
                items.append({"id": message_id, "@removed": {"reason": "deleted"}})
        return items, f"fake-delta:{self.box.seq}"

    async def patch_message(self, message_id: str, body: dict[str, Any]) -> None:
        if message_id not in self.box.messages:
            return
        if "isRead" in body:
            self.box.set_read(message_id, body["isRead"])
        if "flag" in body:
            self.box.set_flag(message_id, body["flag"]["flagStatus"] == "flagged")

    async def move(self, message_id: str, destination_id: str) -> dict[str, Any] | None:
        if message_id not in self.box.messages:
            return None
        destination = self.box.folder(destination_id)
        if destination not in self.box.folders:
            raise GraphError("destination not found")
        self.box.move(message_id, destination)
        return self.box.resource(self.box.messages[message_id])

    async def create_folder(self, name: str, parent_id: str | None) -> dict[str, Any]:
        parent = parent_id or ROOT
        if any(f["displayName"] == name and f["parentFolderId"] == parent for f in self.box.folders.values()):
            raise FolderExists(name)
        return self.box.folder_resource(self.box.add_folder(name, parent_id))

    async def rename_folder(self, folder_id: str, name: str) -> None:
        folder = self.box.folders[folder_id]
        if any(
            f["displayName"] == name and f["parentFolderId"] == folder["parentFolderId"] and fid != folder_id
            for fid, f in self.box.folders.items()
        ):
            raise FolderExists(name)
        folder["displayName"] = name

    async def delete_folder(self, folder_id: str) -> None:
        """Like Outlook: the folder, its folders and their mail go to Deleted Items."""
        if folder_id not in self.box.folders:
            return
        self.box.folders[folder_id]["parentFolderId"] = self.box.well_known["deleteditems"]

    async def message_body(self, message_id: str) -> dict[str, Any]:
        message = self.box.messages.get(message_id)
        if message is None:
            raise GraphError("not found")
        body = {"contentType": "html", "content": message.html} if message.html is not None else {
            "contentType": "text", "content": message.text or ""
        }
        headers = [{"name": name, "value": value} for name, value in message.headers.items()]
        return {"body": body, "internetMessageHeaders": headers}

    async def inline_attachments(self, message_id: str) -> list[dict[str, Any]]:
        return []

    async def send_mime(self, raw: bytes) -> None:
        self.box.sent.append(raw)

    async def create_draft_mime(self, raw: bytes) -> str:
        draft_id = f"draft-{next(self.box._ids)}"  # noqa: SLF001
        self.box.drafts[draft_id] = raw
        return draft_id

    async def delete_message(self, message_id: str) -> None:
        self.box.drafts.pop(message_id, None)
        self.box.messages.pop(message_id, None)
