import json
from datetime import datetime, timezone

import pytest
from sqlalchemy import select

from app.ask import answer
from app.ask.index import clean, index_batch
from app.config import get_settings
from app.db import sessionmaker
from app.gmail.client import FakeGmailClient
from app.models import Message
from tests.test_flow import EMAIL, changes, connect


async def ask(client, question, **filters):
    filters.setdefault("cloud_ai", True)
    r = await client.post("/v1/ask", json=dict(question=question, tz="America/Chicago", **filters))
    assert r.status_code == 200
    events = [json.loads(line[6:]) for line in r.text.splitlines() if line.startswith("data: ")]
    assert "event: final" in r.text, r.text
    return events[-1]


@pytest.fixture(autouse=True)
def no_external_model(monkeypatch):
    monkeypatch.setattr(get_settings(), "anthropic_api_key", "")


async def test_search_and_scope(signed_in):
    a = await connect(signed_in)
    b = await connect(signed_in, "other@example.com")
    # Fake accounts contain the same RFC Message-ID. Collapse copies only within the chosen scope.
    both = (await ask(signed_in, "priya pipeline"))["matches"]
    first = (await ask(signed_in, "priya", accounts=[a]))["matches"]
    second = (await ask(signed_in, "priya", accounts=[b]))["matches"]
    assert len(both) == len(first) == len(second) == 1
    assert both in [first, second] and first != second
    assert not (await ask(signed_in, "statement", accounts=[b], show=["unread"]))["matches"]
    assert not (await ask(signed_in, "priya", after="2099-01-01T00:00:00Z"))["matches"]
    assert not (await ask(signed_in, "priya", categories=["people"]))["matches"]
    assert not (await ask(signed_in, "unfindablexyz"))["matches"]


async def test_requires_session(client):
    assert (await client.post("/v1/ask", json={"question": "hello"})).status_code == 401


async def test_body_deadline_and_index(signed_in):
    FakeGmailClient.mailbox(EMAIL).deliver("DMV <dmv@example.com>", "Vehicle registration", "Notice",
        text="Your registration expires Jan 31, 2027. See our kiosk in Laketown.")
    await connect(signed_in)
    r = await ask(signed_in, "When does my car registration expire?")
    assert r["answer"] == "Jan 31, 2027"
    assert r["sources"][0]["message_id"] == (await changes(signed_in))["messages"][0]["id"]
    assert await index_batch(get_settings()) == 1
    assert await index_batch(get_settings()) == 0
    assert (await ask(signed_in, "Laketown"))["matches"] == r["matches"]
    await signed_in.post("/v1/messages/actions", json={"ids": r["matches"], "op": "archive"})
    assert not (await ask(signed_in, "Laketown"))["matches"]


async def test_refunds_followup(signed_in):
    box = FakeGmailClient.mailbox(EMAIL)
    for title, body in [("A", "Order total: $13.25"), ("B", "Refund: $2.05"), ("C", "Amount paid: $3.50")]:
        box.deliver("Amazon <orders@amazon.example>", title, body, text=body)
    await connect(signed_in)
    async with sessionmaker()() as db:
        for m in await db.scalars(select(Message)):
            m.received_at = datetime(2025, 10 if m.subject == "C" else 11, 12, tzinfo=timezone.utc)
        await db.commit()
    question = "How much did I spend on Amazon in November 2025?"
    r = await ask(signed_in, question)
    assert r["answer"] == "$11.20" and len(r["items"]) == 2
    assert (await ask(signed_in, "And October 2025?", previous=question))["answer"] == "$3.50"


async def test_grounded_and_rejected(signed_in, monkeypatch):
    FakeGmailClient.mailbox(EMAIL).deliver("Priya Shah <priya@example.com>", "Meeting", "Schedule",
                                         text="Thursday works at 3pm.")
    await connect(signed_in)
    monkeypatch.setattr(get_settings(), "anthropic_api_key", "mock-only")
    proposal = answer.Answer(answer="Thursday works at 3pm.", evidence=[
        answer.Evidence(source=0, quote="Thursday works at 3pm.")], confidence="high")

    async def mock(*args):
        return proposal
    monkeypatch.setattr(answer, "generate", mock)
    assert (await ask(signed_in, "What did Priya say about Thursday?"))["answer"] == proposal.answer
    proposal.answer = "Thursday works at 5pm."
    assert (await ask(signed_in, "What did Priya say?"))["kind"] == "not_found"
    proposal.evidence[0].source = -1
    assert (await ask(signed_in, "What did Priya say?"))["kind"] == "not_found"
    assert clean(None, "<style>hidden</style><p>Hello!</p><blockquote>quoted</blockquote>") == "Hello!"


async def test_duplicate_orders_and_currency(signed_in):
    box = FakeGmailClient.mailbox(EMAIL)
    for text in ["Order #12345 Total: $12.30.", "Order #12345 Total: $12.30",
                 "Order #ABCD Total: €18.30", "Shipping estimate only"]:
        box.deliver("Amazon <orders@amazon.example>", "Your Amazon receipt", text, text=text)
    box.deliver("Other <other@example.com>", "Another receipt", "Amazon", text="Total: $9.00")
    await connect(signed_in)
    r = await ask(signed_in, "How much did I spend on Amazon?")
    assert set(r["answer"].split(" · ")) == {"$12.30", "€18.30"}
    assert "Partial" in r["explanation"] and len(r["sources"]) == 2


async def test_wrong_month_and_unsourced_claims():
    docs = [{"id": "a", "subject": "Notice", "text": "Your registration expires January 31, 2027."}]
    proposal = answer.Answer(answer="Registration expires February 31, 2027.", evidence=[
        answer.Evidence(source=0, quote=docs[0]["text"])], confidence="high")
    assert answer.verified(proposal, docs) is None
    proposal.answer = "January 31, 2027"
    assert answer.verified(proposal, docs)["answer"] == proposal.answer
    proposal.evidence[0].quote = "Unrelated information"
    assert answer.verified(proposal, docs) is None
    proposal.evidence.clear()
    assert answer.verified(proposal, docs) is None


async def test_keyword_bypasses_ai_and_budget(signed_in, monkeypatch):
    box = FakeGmailClient.mailbox(EMAIL)
    box.deliver("Priya Shah <priya@example.com>", "Schedule", "Thursday", text="Thursday works at 3pm.")
    await connect(signed_in)
    settings = get_settings()
    monkeypatch.setattr(settings, "anthropic_api_key", "mock-only")
    monkeypatch.setattr(settings, "ask_monthly_tokens", 1)
    assert (await ask(signed_in, "priya"))["kind"] == "results"
    r = await ask(signed_in, "What did Priya say about Thursday?")
    assert r["answer"] == "Thursday works at 3pm." and "budget" in r["notice"]


async def test_model_contract_and_usage(signed_in, monkeypatch):
    import anthropic
    from types import SimpleNamespace
    from app.models import AIUsage

    await connect(signed_in)
    settings = get_settings()
    monkeypatch.setattr(settings, "anthropic_api_key", "mock-only")
    calls = []

    class LocalModel:
        def __init__(self, **kwargs):
            self.messages = self

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            pass

        async def parse(self, **kwargs):
            calls.append(kwargs)
            assert "tool_choice" not in kwargs
            data = answer.Answer(answer="Pipeline review moved", confidence="high",
                                 evidence=[answer.Evidence(source=0, quote="Pipeline review moved")])
            return SimpleNamespace(usage=SimpleNamespace(input_tokens=350, output_tokens=65), parsed_output=data)

        async def create(self, **kwargs):
            calls.append(kwargs)
            doc = json.loads(kwargs["messages"][0]["content"])["messages"][0]
            assert doc["subject"] == "Pipeline review moved"
            data = dict(answer=doc["subject"], confidence="high", evidence=[dict(source=0, quote=doc["subject"])])
            return SimpleNamespace(usage=SimpleNamespace(input_tokens=210, output_tokens=48),
                                   content=[SimpleNamespace(type="tool_use", name="respond", input=data)])

    monkeypatch.setattr(anthropic, "AsyncAnthropic", LocalModel)
    assert (await ask(signed_in, "priya"))["kind"] == "results"
    r = await ask(signed_in, "What did Priya say about the pipeline?")
    assert r["kind"] == "answer"
    assert len(calls) == 1 and calls[0]["model"] == settings.ai_model_fast
    async with sessionmaker()() as session:
        usage = (await session.scalars(select(AIUsage))).one()
        assert (usage.input_tokens, usage.output_tokens) == (210, 48)
    r = await ask(signed_in, "Summarize the pipeline review from Priya")
    assert r["kind"] == "answer"
    assert len(calls) == 2 and calls[-1]["model"] == settings.ai_model_smart


async def test_shared_spend_limit_and_concurrency():
    import asyncio
    from app.ai_budget import reserve, settle, BudgetReached, cost
    from types import SimpleNamespace

    settings = get_settings().model_copy(update={"ai_monthly_cents": 1})
    assert cost("claude-haiku-5-5", 6000, 300) == 7500
    assert cost("claude-sonnet-5-5", 6000, 300) == 150000
    async def attempt(feature):
        return await reserve(settings, feature, settings.ai_model_smart, "sample", 400)
    attempts = await asyncio.gather(attempt("ask-answer"), attempt("compose"), return_exceptions=True)
    assert sum(isinstance(item, BudgetReached) for item in attempts) == 1
    usage = next(item for item in attempts if not isinstance(item, Exception))
    await settle(usage, SimpleNamespace(input_tokens=100, output_tokens=10))
    await attempt("compose")
    with pytest.raises(BudgetReached):
        await reserve(settings, "push", settings.ai_model_fast, "sample", 40_000)
    with pytest.raises(BudgetReached):
        await reserve(settings, "ask-answer", "unpriced", "", 1)


async def test_no_implicit_consent(signed_in, monkeypatch):
    await connect(signed_in)
    monkeypatch.setattr(get_settings(), "anthropic_api_key", "mock-only")
    async def reject(*args):
        pytest.fail("Cloud call without consent")
    monkeypatch.setattr(answer, "generate", reject)
    response = await signed_in.post("/v1/ask", json={"question": "What is the pipeline review?"})
    assert "event: final" in response.text and "AI is off" in response.text
