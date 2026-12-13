"""Gmail REST client. One instance per account; refreshes its access token through the vault.

`FakeGmailClient` is an in-memory mailbox with the same surface, used by the tests and (APP_ENV=dev,
GMAIL_CLIENT=fake) for running the app end to end before the Google Cloud project exists.
"""

import asyncio
import random
import base64
import itertools
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Protocol

import httpx

from ..common import FolderExists, ProviderError
from .oauth import ReauthRequired  # noqa: F401 - re-exported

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


def _rate_limited(response: httpx.Response) -> bool:
    """Gmail reports quota throttling as 403 ("rateLimitExceeded", "RATE_LIMIT_EXCEEDED",
    "Quota exceeded ... per minute per user"), not only 429."""
    if response.status_code != 403:
        return False
    text = response.text.lower().replace("_", "")
    return "ratelimitexceeded" in text or "quota exceeded" in text


class _Pacer:
    """Spaces one mailbox's requests so a burst of fetches stays under Gmail's per-user quota
    (15,000 units a minute; a message get costs 5, so about 50 gets a second at most)."""

    def __init__(self, per_second: float):
        self._gap = 1 / per_second
        self._next = 0.0
        self._lock = asyncio.Lock()

    async def wait(self) -> None:
        async with self._lock:
            now = time.monotonic()
            delay = self._next - now
            self._next = max(now, self._next) + self._gap
        if delay > 0:
            await asyncio.sleep(delay)


# Shared by every client of a mailbox in this process (API and worker each keep their own).
_pacers: dict[str, _Pacer] = {}
REQUESTS_PER_SECOND = 35


class GmailError(ProviderError):
    service = "Gmail"


class LabelExists(GmailError, FolderExists):
    """A label with that name (path) already exists."""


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
    async def list_ids(
        self, label_id: str | None, query: str | None, page_token: str | None, limit: int
    ) -> tuple[list[str], str | None]: ...
    async def list_labels(self) -> list[dict[str, Any]]: ...
    async def get_label(self, label_id: str) -> dict[str, Any] | None: ...
    async def create_label(self, name: str) -> str: ...
    async def rename_label(self, label_id: str, name: str) -> None: ...
    async def delete_label(self, label_id: str) -> None: ...
    async def send(self, raw: bytes, thread_id: str | None) -> str: ...
    async def create_draft(self, raw: bytes, thread_id: str | None) -> str: ...
    async def update_draft(self, draft_id: str, raw: bytes, thread_id: str | None) -> str: ...
    async def delete_draft(self, draft_id: str) -> None: ...
    async def watch(self, topic: str) -> dict[str, Any]: ...


# MARK: - Google


@dataclass
class AccessToken:
    value: str
    expires_at: datetime


class GoogleGmailClient:
    """`get_token(force_refresh)` comes from the vault (sync.token_getter) and may raise ReauthRequired."""

    def __init__(self, http: httpx.AsyncClient, get_token: Callable[[bool], Awaitable[str]], mailbox: str = ""):
        self._http = http
        self._get_token = get_token
        self._pacer = _pacers.setdefault(mailbox, _Pacer(REQUESTS_PER_SECOND))

    async def _request(self, method: str, path: str, **kwargs: Any) -> httpx.Response:
        refreshed = False
        for attempt in range(5):
            token = await self._get_token(refreshed)
            await self._pacer.wait()
            response = await self._http.request(
                method, f"{API}{path}", headers={"Authorization": f"Bearer {token}"}, timeout=30, **kwargs
            )
            if response.status_code == 401 and not refreshed:
                refreshed = True
                continue
            if response.status_code == 401:
                raise ReauthRequired(response.text)
            if response.status_code in (429, 500, 502, 503, 504) and attempt < 4:
                await asyncio.sleep(0.5 * 2**attempt + random.random() * 0.5)
                continue
            if _rate_limited(response) and attempt < 4:
                # The quota refills over a minute; wait long enough for some of it to come back.
                await asyncio.sleep(4 * 2**attempt + random.random())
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

    async def list_ids(
        self, label_id: str | None, query: str | None, page_token: str | None, limit: int
    ) -> tuple[list[str], str | None]:
        """One page of a folder, newest first: by label, by search query, or both."""
        params: dict[str, Any] = {"maxResults": min(500, limit)}
        if label_id:
            params["labelIds"] = label_id
        if query:
            params["q"] = query
        if page_token:
            params["pageToken"] = page_token
        data = await self._json("GET", "/messages", params=params)
        return [item["id"] for item in data.get("messages", [])], data.get("nextPageToken")

    async def get_metadata(self, message_id: str) -> dict[str, Any] | None:
        response = await self._request(
            "GET", f"/messages/{message_id}", params={"format": "full", "fields": METADATA_FIELDS}
        )
        if response.status_code == 404:
            return None
        if response.status_code >= 400:
            raise GmailError(f"get {message_id}: {response.status_code} {response.text[:200]}")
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
            raise GmailError(f"get {message_id}: {response.status_code} {response.text[:200]}")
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

    async def get_label(self, label_id: str) -> dict[str, Any] | None:
        """The label with its counts (labels.list leaves the counts out)."""
        response = await self._request("GET", f"/labels/{label_id}")
        if response.status_code == 404:
            return None
        if response.status_code >= 400:
            raise GmailError(f"label {label_id}: {response.status_code}")
        return response.json()

    async def create_label(self, name: str) -> str:
        response = await self._request(
            "POST",
            "/labels",
            json={"name": name, "labelListVisibility": "labelShow", "messageListVisibility": "show"},
        )
        if response.status_code == 409:
            raise LabelExists(name)
        if response.status_code >= 400:
            raise GmailError(f"create label: {response.status_code} {response.text[:300]}")
        return response.json()["id"]

    async def rename_label(self, label_id: str, name: str) -> None:
        response = await self._request("PATCH", f"/labels/{label_id}", json={"name": name})
        if response.status_code == 409:
            raise LabelExists(name)
        if response.status_code >= 400:
            raise GmailError(f"rename label: {response.status_code} {response.text[:300]}")

    async def delete_label(self, label_id: str) -> None:
        response = await self._request("DELETE", f"/labels/{label_id}")
        if response.status_code >= 400 and response.status_code != 404:
            raise GmailError(f"delete label {label_id}: {response.status_code}")

    async def send(self, raw: bytes, thread_id: str | None) -> str:
        body: dict[str, Any] = {"raw": base64.urlsafe_b64encode(raw).decode()}
        if thread_id:
            body["threadId"] = thread_id
        return (await self._json("POST", "/messages/send", json=body))["id"]

    @staticmethod
    def _draft_body(raw: bytes, thread_id: str | None) -> dict[str, Any]:
        message: dict[str, Any] = {"raw": base64.urlsafe_b64encode(raw).decode()}
        if thread_id:
            message["threadId"] = thread_id
        return {"message": message}

    async def create_draft(self, raw: bytes, thread_id: str | None) -> str:
        return (await self._json("POST", "/drafts", json=self._draft_body(raw, thread_id)))["id"]

    async def update_draft(self, draft_id: str, raw: bytes, thread_id: str | None) -> str:
        body = self._draft_body(raw, thread_id) | {"id": draft_id}
        return (await self._json("PUT", f"/drafts/{draft_id}", json=body))["id"]

    async def delete_draft(self, draft_id: str) -> None:
        response = await self._request("DELETE", f"/drafts/{draft_id}")
        if response.status_code >= 400 and response.status_code != 404:
            raise GmailError(f"delete draft {draft_id}: {response.status_code}")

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
        self.labels: dict[str, str] = {
            name: name for name in ("INBOX", "UNREAD", "STARRED", "SENT", "DRAFT", "SPAM", "TRASH", "IMPORTANT")
        }
        self.history: list[dict[str, Any]] = []
        self.history_id = 1000
        self.sent: list[tuple[bytes, str | None]] = []
        self.drafts: dict[str, tuple[bytes, str | None]] = {}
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
        labels: set[str] | None = None,
    ) -> str:
        """Adds a message. `labels` replaces the default INBOX (e.g. {"SENT"} or {"SPAM"})."""
        number = next(self._ids)
        message_id = f"m{number:05d}"
        labels = (set(labels) if labels is not None else {"INBOX"}) | ({"UNREAD"} if unread else set())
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

    async def list_ids(
        self, label_id: str | None, query: str | None, page_token: str | None, limit: int
    ) -> tuple[list[str], str | None]:
        matches = [
            m for m in self.box.messages.values()
            if (label_id is None or label_id in m.label_ids) and _fake_query_matches(query, m.label_ids)
        ]
        matches.sort(key=lambda m: m.internal_ms, reverse=True)
        start = int(page_token or 0)
        page = matches[start:start + limit]
        more = start + limit < len(matches)
        return [m.id for m in page], str(start + limit) if more else None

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

    async def get_label(self, label_id: str) -> dict[str, Any] | None:
        if label_id not in self.box.labels:
            return None
        members = [m for m in self.box.messages.values() if label_id in m.label_ids]
        return {
            "id": label_id,
            "name": self.box.labels[label_id],
            "type": "system" if label_id == self.box.labels[label_id] else "user",
            "messagesTotal": len(members),
            "messagesUnread": sum(1 for m in members if "UNREAD" in m.label_ids),
        }

    async def create_label(self, name: str) -> str:
        if name in self.box.labels.values():
            raise LabelExists(name)
        label_id = f"Label_{next(self.box._ids)}"
        self.box.labels[label_id] = name
        return label_id

    async def rename_label(self, label_id: str, name: str) -> None:
        if label_id not in self.box.labels:
            raise GmailError("not found")
        if any(other == name and key != label_id for key, other in self.box.labels.items()):
            raise LabelExists(name)
        self.box.labels[label_id] = name

    async def delete_label(self, label_id: str) -> None:
        self.box.labels.pop(label_id, None)
        for message in self.box.messages.values():
            message.label_ids.discard(label_id)

    async def send(self, raw: bytes, thread_id: str | None) -> str:
        self.box.sent.append((raw, thread_id))
        return f"sent{len(self.box.sent)}"

    async def create_draft(self, raw: bytes, thread_id: str | None) -> str:
        draft_id = f"r-{next(self.box._ids)}"  # noqa: SLF001
        self.box.drafts[draft_id] = (raw, thread_id)
        return draft_id

    async def update_draft(self, draft_id: str, raw: bytes, thread_id: str | None) -> str:
        if draft_id not in self.box.drafts:
            raise GmailError(f"no draft {draft_id}")
        self.box.drafts[draft_id] = (raw, thread_id)
        return draft_id

    async def delete_draft(self, draft_id: str) -> None:
        self.box.drafts.pop(draft_id, None)

    async def watch(self, topic: str) -> dict[str, Any]:
        expiration = int((time.time() + 7 * 86400) * 1000)
        return {"historyId": str(self.box.history_id), "expiration": str(expiration)}


def _fake_query_matches(query: str | None, label_ids: set[str]) -> bool:
    """The `in:` / `-in:` terms of a Gmail search, enough for the folder queries the app uses."""
    names = {"inbox": "INBOX", "spam": "SPAM", "trash": "TRASH", "draft": "DRAFT", "sent": "SENT", "chats": "CHAT"}
    for term in (query or "").split():
        negate = term.startswith("-")
        key, _, value = term.lstrip("-").partition(":")
        if key != "in" or value not in names:
            continue
        if (names[value] in label_ids) == negate:
            return False
    return True


def now_utc() -> datetime:
    return datetime.now(timezone.utc)
