"""Gmail REST client. One instance per account; refreshes its access token through the vault.

`FakeGmailClient` is an in-memory mailbox with the same surface, used by the tests and (APP_ENV=dev,
GMAIL_CLIENT=fake) for running the app end to end before the Google Cloud project exists.
"""

import asyncio
import base64
import itertools
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Protocol

import httpx

from .oauth import ReauthRequired

API = "https://gmail.googleapis.com/gmail/v1/users/me"
# Everything a list row needs, without body data (keeps the first sync light).
METADATA_FIELDS = (
    "id,threadId,labelIds,snippet,internalDate,"
    "payload(mimeType,headers,parts(filename,mimeType,parts(filename,mimeType,parts(filename,mimeType))))"
)
METADATA_HEADERS = {
    "from", "to", "cc", "subject", "date", "message-id", "references", "list-unsubscribe", "list-unsubscribe-post",
}


class HistoryExpired(Exception):
    """The stored history ID is too old (Gmail keeps about a week); do a full resync."""


class GmailError(Exception):
    pass


class GmailClient(Protocol):
    async def get_profile(self) -> dict[str, Any]: ...
    async def list_inbox_ids(self, limit: int) -> list[str]: ...
    async def get_metadata(self, message_id: str) -> dict[str, Any] | None: ...
    async def get_labels_only(self, message_id: str) -> dict[str, Any] | None: ...
    async def get_full(self, message_id: str) -> dict[str, Any]: ...
    async def get_attachment(self, message_id: str, attachment_id: str) -> bytes: ...
    async def list_history(self, start_history_id: int) -> tuple[list[dict[str, Any]], int]: ...
    async def modify(self, message_ids: list[str], add: list[str], remove: list[str]) -> None: ...
    async def trash(self, message_id: str) -> None: ...
    async def untrash(self, message_id: str) -> None: ...
    async def list_labels(self) -> list[dict[str, Any]]: ...
    async def create_label(self, name: str) -> str: ...
    async def send(self, raw: bytes, thread_id: str | None) -> str: ...
    async def watch(self, topic: str) -> dict[str, Any]: ...


# MARK: - Google


@dataclass
class AccessToken:
    value: str
    expires_at: datetime


class GoogleGmailClient:
    """`get_token(force_refresh)` comes from the vault (sync.token_getter) and may raise ReauthRequired."""

    def __init__(self, http: httpx.AsyncClient, get_token: Callable[[bool], Awaitable[str]]):
        self._http = http
        self._get_token = get_token

    async def _request(self, method: str, path: str, **kwargs: Any) -> httpx.Response:
        refreshed = False
        for attempt in range(4):
            token = await self._get_token(refreshed)
            response = await self._http.request(
                method, f"{API}{path}", headers={"Authorization": f"Bearer {token}"}, timeout=30, **kwargs
            )
            if response.status_code == 401 and not refreshed:
                refreshed = True
                continue
            if response.status_code == 401:
                raise ReauthRequired(response.text)
            if response.status_code in (429, 500, 502, 503, 504) and attempt < 3:
                await asyncio.sleep(0.5 * 2**attempt)
                continue
            return response
        return response

    async def _json(self, method: str, path: str, **kwargs: Any) -> dict[str, Any]:
        response = await self._request(method, path, **kwargs)
        if response.status_code >= 400:
            raise GmailError(f"{method} {path}: {response.status_code} {response.text[:300]}")
        return response.json() if response.content else {}

    async def get_profile(self) -> dict[str, Any]:
        return await self._json("GET", "/profile")

    async def list_inbox_ids(self, limit: int) -> list[str]:
        ids: list[str] = []
        page_token: str | None = None
        while len(ids) < limit:
            params: dict[str, Any] = {"labelIds": "INBOX", "maxResults": min(500, limit - len(ids))}
            if page_token:
                params["pageToken"] = page_token
            data = await self._json("GET", "/messages", params=params)
            ids += [item["id"] for item in data.get("messages", [])]
            page_token = data.get("nextPageToken")
            if not page_token:
                break
        return ids[:limit]

    async def get_metadata(self, message_id: str) -> dict[str, Any] | None:
        response = await self._request(
            "GET", f"/messages/{message_id}", params={"format": "full", "fields": METADATA_FIELDS}
        )
        if response.status_code == 404:
            return None
        if response.status_code >= 400:
            raise GmailError(f"get {message_id}: {response.status_code}")
        data = response.json()
        # Keep only the headers we use (format=full returns them all).
        payload = data.get("payload", {})
        payload["headers"] = [h for h in payload.get("headers", []) if h["name"].lower() in METADATA_HEADERS]
        return data

    async def get_labels_only(self, message_id: str) -> dict[str, Any] | None:
        response = await self._request("GET", f"/messages/{message_id}", params={"format": "minimal"})
        if response.status_code == 404:
            return None
        if response.status_code >= 400:
            raise GmailError(f"get {message_id}: {response.status_code}")
        return response.json()

    async def get_full(self, message_id: str) -> dict[str, Any]:
        return await self._json("GET", f"/messages/{message_id}", params={"format": "full"})

    async def get_attachment(self, message_id: str, attachment_id: str) -> bytes:
        data = await self._json("GET", f"/messages/{message_id}/attachments/{attachment_id}")
        return base64.urlsafe_b64decode(data.get("data", "") + "==")

    async def list_history(self, start_history_id: int) -> tuple[list[dict[str, Any]], int]:
        records: list[dict[str, Any]] = []
        page_token: str | None = None
        latest = start_history_id
        while True:
            params: dict[str, Any] = {"startHistoryId": start_history_id, "maxResults": 500}
            if page_token:
                params["pageToken"] = page_token
            response = await self._request("GET", "/history", params=params)
            if response.status_code == 404:
                raise HistoryExpired()
            if response.status_code >= 400:
                raise GmailError(f"history: {response.status_code} {response.text[:300]}")
            data = response.json()
            records += data.get("history", [])
            latest = int(data.get("historyId", latest))
            page_token = data.get("nextPageToken")
            if not page_token:
                return records, latest

    async def modify(self, message_ids: list[str], add: list[str], remove: list[str]) -> None:
        for start in range(0, len(message_ids), 1000):
            await self._json(
                "POST",
                "/messages/batchModify",
                json={"ids": message_ids[start:start + 1000], "addLabelIds": add, "removeLabelIds": remove},
            )

    async def trash(self, message_id: str) -> None:
        await self._json("POST", f"/messages/{message_id}/trash")

    async def untrash(self, message_id: str) -> None:
        await self._json("POST", f"/messages/{message_id}/untrash")

    async def list_labels(self) -> list[dict[str, Any]]:
        return (await self._json("GET", "/labels")).get("labels", [])

    async def create_label(self, name: str) -> str:
        data = await self._json(
            "POST",
            "/labels",
            json={"name": name, "labelListVisibility": "labelShow", "messageListVisibility": "show"},
        )
        return data["id"]

    async def send(self, raw: bytes, thread_id: str | None) -> str:
        body: dict[str, Any] = {"raw": base64.urlsafe_b64encode(raw).decode()}
        if thread_id:
            body["threadId"] = thread_id
        return (await self._json("POST", "/messages/send", json=body))["id"]

    async def watch(self, topic: str) -> dict[str, Any]:
        # No label filter: archive and delete elsewhere (label removals) must reach us too.
        return await self._json("POST", "/watch", json={"topicName": topic})


# MARK: - Fake


@dataclass
class FakeMessage:
    id: str
    thread_id: str
    label_ids: set[str]
    headers: dict[str, str]
    snippet: str
    internal_ms: int
    html: str | None = None
    text: str | None = "Hello"
    attachments: list[str] = field(default_factory=list)


class FakeMailbox:
    """One fake Gmail mailbox with a history log, so incremental sync behaves like the real thing."""

    def __init__(self, email: str):
        self.email = email
        self.messages: dict[str, FakeMessage] = {}
        self.labels: dict[str, str] = {"INBOX": "INBOX", "UNREAD": "UNREAD", "STARRED": "STARRED", "TRASH": "TRASH"}
        self.history: list[dict[str, Any]] = []
        self.history_id = 1000
        self.sent: list[tuple[bytes, str | None]] = []
        self._ids = itertools.count(1)

    def _record(self, kind: str, message: FakeMessage, labels: list[str] | None = None) -> None:
        self.history_id += 1
        entry: dict[str, Any] = {"id": str(self.history_id)}
        item = {"message": {"id": message.id, "threadId": message.thread_id, "labelIds": sorted(message.label_ids)}}
        if labels is not None:
            item["labelIds"] = labels
        entry[kind] = [item]
        self.history.append(entry)

    def deliver(
        self,
        sender: str,
        subject: str,
        snippet: str = "",
        *,
        unread: bool = True,
        html: str | None = None,
        text: str | None = "Hello",
        attachments: list[str] | None = None,
        list_unsubscribe: str | None = None,
    ) -> str:
        number = next(self._ids)
        message_id = f"m{number:05d}"
        labels = {"INBOX"} | ({"UNREAD"} if unread else set())
        headers = {
            "From": sender,
            "To": self.email,
            "Subject": subject,
            "Message-ID": f"<{message_id}@fake.example>",
        }
        if list_unsubscribe:
            headers["List-Unsubscribe"] = list_unsubscribe
        message = FakeMessage(
            id=message_id,
            thread_id=f"t{number:05d}",
            label_ids=labels,
            headers=headers,
            snippet=snippet or subject,
            internal_ms=int(time.time() * 1000) - (10_000 - number) * 60_000,
            html=html,
            text=text,
            attachments=attachments or [],
        )
        self.messages[message_id] = message
        self._record("messagesAdded", message)
        return message_id

    def set_labels(self, message_id: str, add: list[str], remove: list[str]) -> None:
        message = self.messages[message_id]
        added = [label for label in add if label not in message.label_ids]
        removed = [label for label in remove if label in message.label_ids]
        message.label_ids |= set(added)
        message.label_ids -= set(removed)
        if added:
            self._record("labelsAdded", message, added)
        if removed:
            self._record("labelsRemoved", message, removed)

    def delete(self, message_id: str) -> None:
        message = self.messages.pop(message_id)
        self._record("messagesDeleted", message)

    def resource(self, message: FakeMessage, full: bool) -> dict[str, Any]:
        parts: list[dict[str, Any]] = []
        if message.text is not None:
            parts.append({
                "mimeType": "text/plain",
                "filename": "",
                "headers": [{"name": "Content-Type", "value": "text/plain; charset=utf-8"}],
                "body": {"data": base64.urlsafe_b64encode(message.text.encode()).decode()} if full else {},
            })
        if message.html is not None:
            parts.append({
                "mimeType": "text/html",
                "filename": "",
                "headers": [{"name": "Content-Type", "value": "text/html; charset=utf-8"}],
                "body": {"data": base64.urlsafe_b64encode(message.html.encode()).decode()} if full else {},
            })
        for name in message.attachments:
            parts.append({"mimeType": "application/pdf", "filename": name, "headers": [], "body": {"attachmentId": name}})
        return {
            "id": message.id,
            "threadId": message.thread_id,
            "labelIds": sorted(message.label_ids),
            "snippet": message.snippet,
            "internalDate": str(message.internal_ms),
            "payload": {
                "mimeType": "multipart/mixed",
                "headers": [{"name": name, "value": value} for name, value in message.headers.items()],
                "parts": parts,
            },
        }


class FakeGmailClient:
    mailboxes: dict[str, FakeMailbox] = {}

    def __init__(self, email: str):
        self.box = self.mailbox(email)

    @classmethod
    def mailbox(cls, email: str) -> FakeMailbox:
        if email not in cls.mailboxes:
            cls.mailboxes[email] = FakeMailbox(email)
        return cls.mailboxes[email]

    async def get_profile(self) -> dict[str, Any]:
        return {"emailAddress": self.box.email, "historyId": str(self.box.history_id)}

    async def list_inbox_ids(self, limit: int) -> list[str]:
        inbox = [m for m in self.box.messages.values() if "INBOX" in m.label_ids]
        inbox.sort(key=lambda m: m.internal_ms, reverse=True)
        return [m.id for m in inbox[:limit]]

    async def get_metadata(self, message_id: str) -> dict[str, Any] | None:
        message = self.box.messages.get(message_id)
        return self.box.resource(message, full=False) if message else None

    async def get_labels_only(self, message_id: str) -> dict[str, Any] | None:
        message = self.box.messages.get(message_id)
        return {"id": message.id, "labelIds": sorted(message.label_ids)} if message else None

    async def get_full(self, message_id: str) -> dict[str, Any]:
        message = self.box.messages.get(message_id)
        if message is None:
            raise GmailError("not found")
        return self.box.resource(message, full=True)

    async def get_attachment(self, message_id: str, attachment_id: str) -> bytes:
        return b""

    async def list_history(self, start_history_id: int) -> tuple[list[dict[str, Any]], int]:
        if self.box.history and start_history_id < int(self.box.history[0]["id"]) - 1:
            raise HistoryExpired()
        return [h for h in self.box.history if int(h["id"]) > start_history_id], self.box.history_id

    async def modify(self, message_ids: list[str], add: list[str], remove: list[str]) -> None:
        for message_id in message_ids:
            if message_id in self.box.messages:
                self.box.set_labels(message_id, add, remove)

    async def trash(self, message_id: str) -> None:
        self.box.set_labels(message_id, ["TRASH"], ["INBOX"])

    async def untrash(self, message_id: str) -> None:
        self.box.set_labels(message_id, [], ["TRASH"])

    async def list_labels(self) -> list[dict[str, Any]]:
        return [
            {"id": label_id, "name": name, "type": "system" if label_id == name else "user"}
            for label_id, name in self.box.labels.items()
        ]

    async def create_label(self, name: str) -> str:
        label_id = f"Label_{len(self.box.labels)}"
        self.box.labels[label_id] = name
        return label_id

    async def send(self, raw: bytes, thread_id: str | None) -> str:
        self.box.sent.append((raw, thread_id))
        return f"sent{len(self.box.sent)}"

    async def watch(self, topic: str) -> dict[str, Any]:
        expiration = int((time.time() + 7 * 86400) * 1000)
        return {"historyId": str(self.box.history_id), "expiration": str(expiration)}


def now_utc() -> datetime:
    return datetime.now(timezone.utc)
