"""Raw MIME (what IMAP returns) → row fields, a preview, and the body as sent."""

import base64
import html as html_lib
import quopri
import re
from datetime import datetime
from email.message import Message as MIMEMessage
from email.parser import BytesParser
from email.policy import compat32

from ..mail_auth import authentication

from ..gmail.parse import INLINE_IMAGE_BUDGET, Body, RowFields, _decode_words, address, address_list

SNIPPET_LENGTH = 200
_TAGS = re.compile(r"<(script|style)\b.*?</\1>|<[^>]+>", re.IGNORECASE | re.DOTALL)
_SPACE = re.compile(r"\s+")
_IDS = re.compile(r"<[^>]+>")


def _parse(raw: bytes) -> MIMEMessage:
    return BytesParser(policy=compat32).parsebytes(raw)


def _decode(payload: bytes, encoding: str, partial: bool) -> bytes:
    encoding = encoding.lower()
    if encoding == "base64":
        cleaned = re.sub(rb"[^A-Za-z0-9+/=]", b"", payload)
        if partial:
            cleaned = cleaned[: len(cleaned) - len(cleaned) % 4]
        try:
            return base64.b64decode(cleaned + b"=" * (-len(cleaned) % 4))
        except ValueError:
            return b""
    if encoding == "quoted-printable":
        return quopri.decodestring(payload)
    return payload


def _part_text(part: MIMEMessage, partial: bool = False) -> str:
    payload = part.get_payload(decode=False)
    if not isinstance(payload, str):
        return ""
    raw = payload.encode("latin-1", errors="replace")
    data = _decode(raw, part.get("Content-Transfer-Encoding", "7bit").strip(), partial)
    charset = part.get_content_charset() or "utf-8"
    try:
        return data.decode(charset, errors="replace")
    except LookupError:
        return data.decode("utf-8", errors="replace")


def preview(message: MIMEMessage) -> str:
    """A one-line preview from the first text part (plain preferred), cut to SNIPPET_LENGTH."""
    plain = html = None
    for part in message.walk():
        if part.is_multipart() or (part.get("Content-Disposition") or "").lower().startswith("attachment"):
            continue
        kind = part.get_content_type()
        if kind == "text/plain" and plain is None:
            plain = _part_text(part, partial=True)
        elif kind == "text/html" and html is None:
            html = _part_text(part, partial=True)
    text = plain if plain and plain.strip() else html_lib.unescape(_TAGS.sub(" ", html or ""))
    return _SPACE.sub(" ", text).strip()[:SNIPPET_LENGTH]


def thread_root(headers: MIMEMessage) -> str:
    """The first message of the conversation: References' first ID, else In-Reply-To, else this one."""
    for name in ("References", "In-Reply-To", "Message-ID"):
        found = _IDS.findall(headers.get(name) or "")
        if found:
            return found[0]
    return ""


def row_fields(header: bytes, prefix: bytes, received_at: datetime, attachments: bool) -> RowFields:
    message = _parse(header.rstrip(b"\r\n") + b"\r\n\r\n" + prefix)
    sender = address(message.get("From") or "")
    return RowFields(
        thread_id=thread_root(message),
        label_ids=[],
        from_name=sender["name"] or sender["email"],
        from_email=sender["email"],
        to=address_list(message.get("To")),
        cc=address_list(message.get("Cc")),
        subject=_decode_words(message.get("Subject") or "").strip(),
        snippet=preview(message),
        received_at=received_at,
        has_attachments=attachments,
        rfc_message_id=(message.get("Message-ID") or "").strip() or None,
        references=message.get("References"),
        list_unsubscribe=message.get("List-Unsubscribe"),
        list_unsubscribe_post=message.get("List-Unsubscribe-Post"),
    )


def body(raw: bytes) -> tuple[Body, dict[str, str]]:
    """The first HTML and plain-text parts, with `cid:` images folded in as data URIs, and the headers."""
    message = _parse(raw)
    html: str | None = None
    text: str | None = None
    inline: list[MIMEMessage] = []
    for part in message.walk():
        if part.is_multipart():
            continue
        disposition = (part.get("Content-Disposition") or "").lower()
        kind = part.get_content_type()
        if kind == "text/html" and html is None and not disposition.startswith("attachment"):
            html = _part_text(part)
        elif kind == "text/plain" and text is None and not disposition.startswith("attachment"):
            text = _part_text(part)
        elif kind.startswith("image/") and part.get("Content-ID"):
            inline.append(part)
    if html and inline:
        budget = INLINE_IMAGE_BUDGET
        for part in inline:
            cid = (part.get("Content-ID") or "").strip().strip("<>")
            if not cid or f"cid:{cid}".lower() not in html.lower():
                continue
            data = part.get_payload(decode=True) or b""
            if len(data) > budget:
                continue
            budget -= len(data)
            uri = f"data:{part.get_content_type()};base64,{base64.b64encode(data).decode()}"
            html = re.sub(rf"cid:{re.escape(cid)}", uri, html, flags=re.IGNORECASE)
    headers: dict[str, str] = {}
    for name, value in message.items():
        headers.setdefault(name.lower(), str(value))
    checks = authentication("icloud", ((name, str(value)) for name, value in message.items()))
    return Body(html=html, text=text, authentication=checks), headers
