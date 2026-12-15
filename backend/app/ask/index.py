"""Body search without putting decrypted emails or plaintext lexemes in Postgres."""
import asyncio
import hashlib
import html
import logging
import re

from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert

from .. import crypto
from ..db import sessionmaker
from ..models import AskChunk, Message

log = logging.getLogger(__name__)
CHARS = 1600
OVERLAP = 200
LIMIT = 80_000


def clean(text: str | None, markup: str | None = None) -> str:
    if not text or not text.strip():
        value = (markup or "")[:500_000]
        value = re.sub(r"(?is)<(script|style|blockquote)\b[^>]*>.*?</\1\s*>", " ", value)
        value = re.sub(r"(?i)<(?:br|/p|/tr|/div)\b[^>]*>", "\n", value)
        text = html.unescape(re.sub(r"<[^>]*>", " ", value))
    text = re.split(r"(?im)^(?:On .{1,300} wrote:|-- $|-+\s*Original Message\s*-+|From: .+\nSent: )",
                    text[:LIMIT].replace("\r", ""))[0]
    return "\n".join(" ".join(line.split()) for line in text.splitlines()
                     if line.strip() and not line.lstrip().startswith(">"))


def chunks(text):
    return [text[i:i + CHARS] for i in range(0, max(1, len(text) - OVERLAP), CHARS - OVERLAP)]


def fingerprints(words, key):
    secret = hashlib.sha256(b"ask-index-v1:" + key.encode()).digest()
    return [int.from_bytes(hashlib.blake2b(word.encode(), key=secret, digest_size=8).digest(), signed=True)
            for word in set(words)]


async def index_batch(settings):
    async with sessionmaker()() as session:
        rows = (await session.execute(
            select(Message.id, Message.body_text, Message.body_html)
            .where(Message.body_fetched_at.is_not(None), Message.in_inbox, ~Message.gone, ~Message.is_trashed,
                   ~select(AskChunk.message_id).where(AskChunk.message_id == Message.id).exists())
            .order_by(Message.received_at.desc()).limit(20)
        )).all()
        for row in rows:
            text = crypto.decrypt(row.body_text)
            body = clean(text, None if text and text.strip() else crypto.decrypt(row.body_html))
            records = [dict(message_id=row.id, ordinal=i, terms=fingerprints(
                re.findall(r"\w{2,64}", chunk.casefold()), settings.token_vault_key))
                for i, chunk in enumerate(chunks(body))]
            await session.execute(insert(AskChunk).on_conflict_do_nothing(), records)
        await session.commit()
        return len(rows)


async def index_loop(settings):
    while True:
        try:
            full = await index_batch(settings) == 20
        except Exception:
            log.warning("Ask index unavailable. Check database migrations and vault access.")
            full = False
        await asyncio.sleep(1 if full else 30)
