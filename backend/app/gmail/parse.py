"""Gmail message resources → our columns, and MIME parts → the body as sent (SPEC B5 Message)."""

import base64
import html as html_lib
import re
from collections.abc import Awaitable, Callable, Iterator
from dataclasses import dataclass
from datetime import datetime, timezone
from email.header import decode_header, make_header
from email.message import Message as MIMEHeaders
from email.utils import getaddresses, parseaddr
from typing import Any

from ..mail_auth import authentication

# Inline images are folded into the HTML as data URIs, up to this much in total per message.
INLINE_IMAGE_BUDGET = 6 * 1024 * 1024


def _decode_words(value: str) -> str:
    if "=?" not in value:
        return value
    try:
        return str(make_header(decode_header(value)))
    except (UnicodeDecodeError, LookupError, ValueError):
        return value


def headers_of(resource: dict[str, Any]) -> dict[str, str]:
    """Top-level headers, lower-cased names, first occurrence wins."""
    result: dict[str, str] = {}
    for header in resource.get("payload", {}).get("headers", []):
        result.setdefault(header["name"].lower(), header["value"])
    return result


def address(value: str) -> dict[str, str]:
    name, email = parseaddr(_decode_words(value))
    return {"name": name.strip().strip('"'), "email": email.strip()}


def address_list(value: str | None) -> list[dict[str, str]]:
    if not value:
        return []
    return [
        {"name": name.strip().strip('"'), "email": email.strip()}
        for name, email in getaddresses([_decode_words(value)])
        if email
    ]


def _walk(part: dict[str, Any]) -> Iterator[dict[str, Any]]:
    yield part
    for child in part.get("parts", []) or []:
        yield from _walk(child)


def has_attachments(resource: dict[str, Any]) -> bool:
    return any(part.get("filename") for part in _walk(resource.get("payload", {})))


@dataclass
class RowFields:
    thread_id: str
    label_ids: list[str]
    from_name: str
    from_email: str
    to: list[dict[str, str]]
    cc: list[dict[str, str]]
    subject: str
    snippet: str
    received_at: datetime
    has_attachments: bool
    rfc_message_id: str | None
    references: str | None
    list_unsubscribe: str | None
    list_unsubscribe_post: str | None


def row_fields(resource: dict[str, Any]) -> RowFields:
    headers = headers_of(resource)
    sender = address(headers.get("from", ""))
    internal_ms = int(resource.get("internalDate") or 0)
    return RowFields(
        thread_id=resource.get("threadId", ""),
        label_ids=list(resource.get("labelIds", [])),
        # A display name, else the address itself.
        from_name=sender["name"] or sender["email"],
        from_email=sender["email"],
        to=address_list(headers.get("to")),
        cc=address_list(headers.get("cc")),
        subject=_decode_words(headers.get("subject", "")).strip(),
        snippet=_unescape(resource.get("snippet", "")),
        received_at=datetime.fromtimestamp(internal_ms / 1000, tz=timezone.utc),
        has_attachments=has_attachments(resource),
        rfc_message_id=headers.get("message-id"),
        references=headers.get("references"),
        list_unsubscribe=headers.get("list-unsubscribe"),
        list_unsubscribe_post=headers.get("list-unsubscribe-post"),
    )


def _unescape(snippet: str) -> str:
    # Gmail snippets arrive HTML-escaped.
    return html_lib.unescape(snippet)


# MARK: - Body


@dataclass
class Body:
    html: str | None
    text: str | None
    authentication: dict[str, str] | None = None


def _charset(part: dict[str, Any]) -> str:
    headers = MIMEHeaders()
    for header in part.get("headers", []) or []:
        if header["name"].lower() == "content-type":
            headers["Content-Type"] = header["value"]
    return headers.get_content_charset() or "utf-8"


def _content_id(part: dict[str, Any]) -> str | None:
    for header in part.get("headers", []) or []:
        if header["name"].lower() in ("content-id", "x-attachment-id"):
            return header["value"].strip().strip("<>")
    return None


def _is_attachment(part: dict[str, Any]) -> bool:
    for header in part.get("headers", []) or []:
        if header["name"].lower() == "content-disposition" and header["value"].lower().startswith("attachment"):
            return True
    return False


async def _part_bytes(
    part: dict[str, Any], fetch_attachment: Callable[[str], Awaitable[bytes]]
) -> bytes:
    body = part.get("body", {}) or {}
    if body.get("data"):
        return base64.urlsafe_b64decode(body["data"] + "==")
    if body.get("attachmentId"):
        return await fetch_attachment(body["attachmentId"])
    return b""


async def extract_body(
    resource: dict[str, Any], fetch_attachment: Callable[[str], Awaitable[bytes]]
) -> Body:
    """The first HTML and plain-text parts, untouched except that `cid:` images become data URIs so
    inline pictures show as sent."""
    html: str | None = None
    text: str | None = None
    inline: list[dict[str, Any]] = []
    for part in _walk(resource.get("payload", {})):
        mime = (part.get("mimeType") or "").lower()
        if mime.startswith("multipart/"):
            continue
        if part.get("filename") and _is_attachment(part):
            continue
        if mime == "text/html" and html is None:
            html = (await _part_bytes(part, fetch_attachment)).decode(_charset(part), errors="replace")
        elif mime == "text/plain" and text is None and not part.get("filename"):
            text = (await _part_bytes(part, fetch_attachment)).decode(_charset(part), errors="replace")
        elif mime.startswith("image/") and _content_id(part):
            inline.append(part)

    if html and inline:
        budget = INLINE_IMAGE_BUDGET
        for part in inline:
            cid = _content_id(part)
            if not cid or f"cid:{cid}" not in html:
                continue
            data = await _part_bytes(part, fetch_attachment)
            if len(data) > budget:
                continue
            budget -= len(data)
            uri = f"data:{part.get('mimeType')};base64,{base64.b64encode(data).decode()}"
            html = re.sub(rf"cid:{re.escape(cid)}", uri, html, flags=re.IGNORECASE)
    checks = authentication("gmail", ((h["name"], h["value"]) for h in (resource.get("payload", {}).get("headers") or [])))
    return Body(html=html, text=text, authentication=checks)
