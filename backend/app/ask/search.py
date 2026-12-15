"""Scoped retrieval. The model can propose search words, never change the user's scope."""
import asyncio
import calendar
import re
import uuid
from datetime import timedelta
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import AwareDatetime, BaseModel, Field, field_validator
from sqlalchemy import case, func, literal_column, or_, select

from .. import providers
from ..db import sessionmaker
from ..models import Account, AskChunk, Message, utcnow
from .index import OVERLAP, chunks, clean, fingerprints

# The matching GIN expression is in b9429d18c5ea.
VECTOR = literal_column("""(
    setweight(to_tsvector('english', subject), 'A') ||
    setweight(to_tsvector('english', from_name || ' ' || translate(from_email, '@.', '  ')), 'B') ||
    setweight(to_tsvector('english', snippet), 'C')
)""")
STOP = set("""a about am an and any are as at be by can could did do does for from get give had has have how
i in is it last me most much my of on or please say said tell that the their this to was were what when where
which who why will with would you your email emails inbox mail show find s month week yesterday today spend spent
paid total many summarize latest recent recently ordered year during most since also else""".split())
MONTHS = {name.lower(): i for i, name in enumerate(calendar.month_name) if i}
QUESTION = re.compile(r"^(?:what|when|where|why|who|how|which|did|do|does|is|are|can|could|would|will|"
                      r"has|have|summari[sz]e|tell me|give me|remind me|total|list|compare|explain)\b", re.I)
FOLLOW = re.compile(r"^(?:and|also|what about|how about|what else|when was that|what did (?:they|he|she)|"
                    r"how much was (?:that|it)|show me those)\b", re.I)
SPEND = re.compile(r"\b(spen[dt]|spending|total cost|how much (?:did i pay|have i paid))\b", re.I)


class AskRequest(BaseModel):
    cloud_ai: bool = False
    question: str = Field(min_length=1, max_length=1000)
    previous: str = Field(default="", max_length=1000)
    tz: str = Field(default="UTC", max_length=100)
    accounts: list[uuid.UUID] = Field(default_factory=list, max_length=50)
    after: AwareDatetime | None = None
    before: AwareDatetime | None = None
    show: list[str] = Field(default_factory=list, max_length=8)
    categories: list[str] = Field(default_factory=list, max_length=12)

    @field_validator("question")
    @classmethod
    def nonempty(cls, value):
        if not value.strip():
            raise ValueError("Enter a question")
        return value.strip()

    @field_validator("tz")
    @classmethod
    def valid_zone(cls, value):
        try:
            ZoneInfo(value)
        except (ZoneInfoNotFoundError, ValueError):
            raise ValueError("Unknown time zone") from None
        return value

    @property
    def context(self):
        if self.previous and FOLLOW.match(self.question):
            return f"{self.previous} {self.question}"
        return self.question

    @property
    def is_question(self):
        return bool("?" in self.question or QUESTION.match(self.question) or self.context != self.question)


def period(text, now):
    day = now.replace(hour=0, minute=0, second=0, microsecond=0)
    matches = list(re.finditer(r"\b(" + "|".join(MONTHS) + r")(?:\s+(20\d\d))?\b", text.lower()))
    if matches:
        name, year = matches[-1].groups()
        month = MONTHS[name]
        start = day.replace(year=int(year) if year else day.year - int(month > day.month), month=month, day=1)
        return start, start + timedelta(days=calendar.monthrange(start.year, month)[1])
    if "last year" in text.lower():
        return day.replace(year=day.year - 1, month=1, day=1), day.replace(month=1, day=1)
    if "this year" in text.lower():
        return day.replace(month=1, day=1), now
    if "last month" in text.lower():
        end = day.replace(day=1)
        return (end - timedelta(days=1)).replace(day=1), end
    if "this month" in text.lower():
        return day.replace(day=1), now
    if "last week" in text.lower():
        end = day - timedelta(days=day.weekday())
        return end - timedelta(days=7), end
    if "this week" in text.lower():
        return day - timedelta(days=day.weekday()), now
    if "yesterday" in text.lower():
        return day - timedelta(days=1), day
    if "today" in text.lower():
        return day, now
    return None, None


def terms(text):
    return list(dict.fromkeys(w for w in re.findall(r"\w{2,64}", text.casefold())
                              if w not in STOP and w not in MONTHS and not re.fullmatch("20[0-9]{2}", w)))[:16]


def expanded(words):
    result = words.copy()
    for group in ("registration renewal vehicle dmv", "expire expires expiration deadline",
                  "delivery package shipment shipped tracking arriving parcel", "appointment scheduled booking",
                  "receipt receipts order purchase refund invoice", "flight itinerary airline reservation"):
        if set(words).intersection(group.split()):
            result.extend(group.split())
    return list(dict.fromkeys(result))[:30]


def scope(req, user_id):
    conditions = [Account.user_id == user_id, Message.in_inbox, ~Message.gone, ~Message.is_trashed,
                  Message.snoozed_until.is_(None)]
    if req.accounts:
        conditions.append(Message.account_id.in_(req.accounts))
    if req.after:
        conditions.append(Message.received_at >= req.after)
    if req.before:
        conditions.append(Message.received_at < req.before)
    cls = Message.classification
    show = {"unread": ~Message.is_read, "pinned": Message.is_pinned, "attachments": Message.has_attachments,
            "highPriority": cls["priority"].as_string().in_(["urgent", "high"]),
            "vips": cls["vip"].as_boolean().is_(True)}
    conditions.extend(show.get(key, False) for key in req.show)
    if req.categories:
        action = cls["needs_action"].as_string()
        actions = {"needsYou": action.in_(["reply", "pay", "sign"]), "toReply": action == "reply",
                   "toSign": action == "sign", "toPay": action == "pay"}
        conditions.append(or_(*(actions.get(key, cls["category"].as_string() == key) for key in req.categories)))
    return conditions


def merchants(question):
    generic = {"purchase", "purchases", "orders", "order", "receipts", "receipt", "refunds", "pay", "money",
               "including", "after", "at", "buy", "shopping", "cost", "spending", "com", "net"}
    return [w for w in terms(question) if w not in generic]


async def search(req, user_id, settings, extra=()):
    question = req.context
    words = terms(question)
    spending = req.is_question and bool(SPEND.search(question))
    now = utcnow().astimezone(ZoneInfo(req.tz))
    start, end = period(req.question, now)
    if not start and question != req.question:
        start, end = period(req.previous, now)
    if not req.is_question:
        words = list(dict.fromkeys(re.findall(r"\w{1,64}", question.casefold())))[:16]
        start = end = None
    if spending:
        words = merchants(question) or ["receipt", "purchase", "order", "refund", "total", "paid"]
    keys = list(dict.fromkeys((expanded(words) if req.is_question else words) + list(extra)))[:36]
    if not keys:
        return [], False
    # Lexemes are alphanumeric tokens, never user-supplied tsquery syntax.
    query = func.to_tsquery("english", " | ".join(keys))
    body_hits = select(AskChunk.message_id).where(
        AskChunk.terms.overlap(fingerprints(keys, settings.token_vault_key)))
    hit = Message.id.in_(body_hits)
    rank = func.ts_rank_cd(VECTOR, query) + case((hit, 0.25), else_=0)
    if words:
        rank += func.ts_rank_cd(VECTOR, func.to_tsquery("english", " | ".join(words))) * 2
    base = select(Message.id, Message.rfc_message_id, Message.subject, Message.snippet, Message.from_name,
                  Message.from_email, Message.received_at, Account.provider, Account.nickname).join(Account).where(
        *scope(req, user_id), or_(VECTOR.op("@@")(query), hit))
    async with sessionmaker()() as session:
        async def fetch(stmt):
            return (await session.execute(stmt.order_by(rank.desc(), Message.received_at.desc()).limit(31))).all()
        rows = await fetch(base.where(Message.received_at >= start, Message.received_at < end) if start else base)
        # Event dates often differ from the date a notice was sent. Never widen explicit tray filters.
        if not rows and start and not spending and req.is_question:
            rows = await fetch(base)
    unique = {}
    for row in rows:
        unique.setdefault(row.rfc_message_id or row.id, row)

    def score(row):
        subject = row.subject.casefold()
        sender = f"{row.from_name} {row.from_email}".casefold()
        text = f"{subject} {sender} {row.snippet.casefold()}"
        transaction = spending and re.search(r"\b(order|receipt|paid|payment|refund|total)\b", text)
        return sum(4 if w in subject else 3 if w in sender else 1 if w in text else 0 for w in words) + (
            2 if transaction else 0)

    matches = sorted(unique.values(), key=score, reverse=True)
    if not req.is_question and len(words) > 1:
        complete = [r for r in matches if all(w in f"{r.subject} {r.from_name} {r.from_email} {r.snippet}".casefold()
                                             for w in words)]
        matches = complete or matches
    return matches[:30], len(rows) > 30


async def read(row, req, user_id, settings, gate):
    # Each concurrent provider fetch can commit its own encrypted cache entry.
    async with gate, sessionmaker()() as session:
        pair = (await session.execute(select(Message, Account).join(Account)
                                     .where(Message.id == row.id, *scope(req, user_id)))).first()
        if not pair:
            return None
        try:
            async with asyncio.timeout(4):
                body = await providers.message_body(session, *pair, settings)
            text = clean(body.text, body.html)
        except Exception:
            # A disconnected provider must not suppress answers from the other accounts.
            text = ""
    words = expanded(terms(req.context))
    parts = chunks(text or clean(row.snippet))

    def relevance(index):
        part = parts[index].casefold()
        return sum(w in part for w in words)

    best = sorted(sorted(range(len(parts)), key=relevance, reverse=True)[:2])
    # Adjacent chunks overlap. Rejoining them literally duplicates receipt lines and dates.
    excerpt = parts[best[0]]
    if len(best) > 1:
        excerpt += parts[best[1]][OVERLAP:] if best[1] == best[0] + 1 else "\n…\n" + parts[best[1]]
    return {"id": str(row.id), "subject": row.subject[:300], "sender": f"{row.from_name} <{row.from_email}>"[:200],
            "date": row.received_at.astimezone(ZoneInfo(req.tz)).date().isoformat(),
            "account": row.nickname or row.provider, "text": excerpt,
            "partial": not text or len(parts) > 2}
