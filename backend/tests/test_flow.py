"""End to end through the API with the fake Gmail: connect, sync, actions round-trip, snooze, send."""

import asyncio
from datetime import datetime, timedelta, timezone
from email import message_from_bytes
from urllib.parse import parse_qs, urlparse

import pytest
from sqlalchemy import select

from app.config import get_settings
from app.db import sessionmaker
from app.gmail import sync
from app.gmail.client import FakeGmailClient
from app.models import Account, Message, ProviderToken
from app.routes import accounts as accounts_route
from app.security import sign_in_owner

EMAIL = "dan.test@gmail.com"


async def connect(client, email: str = EMAIL) -> str:
    box = FakeGmailClient.mailbox(email)
    if not box.messages:
        box.deliver("Priya Shah <priya@example.com>", "Pipeline review moved", "Can we push it?")
        box.deliver("Card Services <cards@bank.example>", "Your statement is ready", unread=False)
        box.deliver(
            "Outdoor Supply <news@outdoor.example>",
            "Winter layers, 30% off",
            html="<html><body><h1>Sale</h1></body></html>",
            list_unsubscribe="<https://outdoor.example/u>",
        )
    started = await client.post("/v1/accounts/gmail/connect", json={"login_hint": email})
    assert started.status_code == 200, started.text
    assert started.json()["callback_scheme"] == "emaildan"
    callback = urlparse(started.json()["auth_url"])
    back = await client.get(f"{callback.path}?{callback.query}", follow_redirects=False)
    assert back.status_code == 302
    location = urlparse(back.headers["location"])
    assert location.scheme == "emaildan"
    params = parse_qs(location.query)
    assert params["status"] == ["ok"], params
    await asyncio.gather(*accounts_route._background)
    return params["account"][0]


async def changes(client, since: int = 0) -> dict:
    response = await client.get("/v1/sync", params={"since": since})
    assert response.status_code == 200, response.text
    return response.json()


def by_subject(payload: dict) -> dict[str, dict]:
    return {message["subject"]: message for message in payload["messages"]}


async def test_requires_sign_in(client):
    assert (await client.get("/v1/sync")).status_code == 401
    assert (await client.post("/v1/auth/dev", json={"code": "nope"})).status_code == 401


async def test_server_has_one_owner():
    settings = get_settings()
    async with sessionmaker()() as session:
        first = await sign_in_owner(session, "apple-sub-1", settings)
        again = await sign_in_owner(session, "apple-sub-1", settings)
        assert first.id == again.id
        dev = await sign_in_owner(session, None, settings)
        assert dev.id == first.id
        with pytest.raises(Exception) as error:
            await sign_in_owner(session, "someone-else", settings)
        assert error.value.status_code == 403


async def test_connect_stores_encrypted_tokens_and_syncs(signed_in):
    account_id = await connect(signed_in)
    async with sessionmaker()() as session:
        token = await session.get(ProviderToken, account_id)
        assert b"fake-refresh" not in token.refresh_token  # encrypted at rest

    payload = await changes(signed_in)
    assert [a["email"] for a in payload["accounts"]] == [EMAIL]
    assert payload["accounts"][0]["status"] == "ok"
    rows = by_subject(payload)
    assert set(rows) == {"Pipeline review moved", "Your statement is ready", "Winter layers, 30% off"}
    priya = rows["Pipeline review moved"]
    assert priya["from_name"] == "Priya Shah" and priya["from_email"] == "priya@example.com"
    assert priya["is_read"] is False
    assert rows["Your statement is ready"]["is_read"] is True
    assert rows["Winter layers, 30% off"]["has_list_unsubscribe"] is True
    assert payload["removed"] == []

    # Nothing changed: an empty delta.
    again = await changes(signed_in, payload["cursor"])
    assert again["messages"] == [] and again["removed"] == []


async def test_changes_in_gmail_reach_the_app(signed_in):
    await connect(signed_in)
    first = await changes(signed_in)
    rows = by_subject(first)
    box = FakeGmailClient.mailbox(EMAIL)
    statement = next(m for m in box.messages.values() if m.headers["Subject"] == "Your statement is ready")

    # In Gmail web: a new email arrives, one is archived, one is starred.
    box.deliver("Marcus <marcus@example.com>", "Saturday?")
    box.set_labels(statement.id, [], ["INBOX"])
    priya = next(m for m in box.messages.values() if m.headers["Subject"] == "Pipeline review moved")
    box.set_labels(priya.id, ["STARRED"], [])

    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    delta = await changes(signed_in, first["cursor"])
    updated = by_subject(delta)
    assert "Saturday?" in updated
    assert updated["Pipeline review moved"]["is_pinned"] is True
    assert delta["removed"] == [rows["Your statement is ready"]["id"]]


async def test_actions_round_trip_to_gmail(signed_in):
    await connect(signed_in)
    rows = by_subject(await changes(signed_in))
    box = FakeGmailClient.mailbox(EMAIL)

    def labels(subject: str) -> set[str]:
        return next(m for m in box.messages.values() if m.headers["Subject"] == subject).label_ids

    async def act(op: str, subject: str, **extra) -> dict:
        response = await signed_in.post("/v1/messages/actions", json={"op": op, "ids": [rows[subject]["id"]], **extra})
        assert response.status_code == 200, response.text
        return response.json()

    await act("read", "Pipeline review moved")
    assert "UNREAD" not in labels("Pipeline review moved")
    await act("unread", "Pipeline review moved")
    assert "UNREAD" in labels("Pipeline review moved")
    await act("pin", "Pipeline review moved")
    assert "STARRED" in labels("Pipeline review moved")

    cursor = (await changes(signed_in))["cursor"]
    await act("archive", "Your statement is ready")
    assert "INBOX" not in labels("Your statement is ready")
    assert (await changes(signed_in, cursor))["removed"] == [rows["Your statement is ready"]["id"]]
    await act("unarchive", "Your statement is ready")  # Undo
    assert "INBOX" in labels("Your statement is ready")

    await act("trash", "Winter layers, 30% off")
    assert {"TRASH"} <= labels("Winter layers, 30% off") and "INBOX" not in labels("Winter layers, 30% off")
    await act("untrash", "Winter layers, 30% off")
    assert "TRASH" not in labels("Winter layers, 30% off") and "INBOX" in labels("Winter layers, 30% off")

    receipts = await box_label(box, "Receipts")
    await act("move", "Your statement is ready", label_id=receipts)
    assert receipts in labels("Your statement is ready") and "INBOX" not in labels("Your statement is ready")
    listed = await signed_in.get(f"/v1/accounts/{rows['Your statement is ready']['account_id']}/labels")
    assert listed.json() == [{"id": receipts, "name": "Receipts"}]


async def box_label(box, name: str) -> str:
    return await FakeGmailClient(box.email).create_label(name)


async def test_snooze_leaves_inbox_then_comes_back(signed_in):
    await connect(signed_in)
    rows = by_subject(await changes(signed_in))
    box = FakeGmailClient.mailbox(EMAIL)
    target = rows["Your statement is ready"]
    until = datetime.now(timezone.utc) + timedelta(hours=3)

    response = await signed_in.post(
        "/v1/messages/actions", json={"op": "snooze", "ids": [target["id"]], "until": until.isoformat()}
    )
    assert response.status_code == 200
    gmail = next(m for m in box.messages.values() if m.headers["Subject"] == "Your statement is ready")
    snooze_label = next(i for i, n in box.labels.items() if n == get_settings().gmail_snooze_label)
    assert "INBOX" not in gmail.label_ids and snooze_label in gmail.label_ids

    # Still sent to the app (Later → Snoozed), with its time.
    snoozed = by_subject(await changes(signed_in))["Your statement is ready"]
    assert snoozed["snoozed_until"] is not None

    # Time passes: the worker brings it back, unread.
    async with sessionmaker()() as session:
        account = (await session.execute(select(Account))).scalar_one()
        message = await session.get(Message, target["id"])
        message.snoozed_until = datetime.now(timezone.utc) - timedelta(minutes=1)
        await session.commit()
        assert account.snooze_label_id == snooze_label
    assert await sync.wake_snoozed(get_settings()) == 1
    assert {"INBOX", "UNREAD"} <= gmail.label_ids and snooze_label not in gmail.label_ids
    back = by_subject(await changes(signed_in))["Your statement is ready"]
    assert back["snoozed_until"] is None and back["is_read"] is False


async def test_body_and_reply(signed_in):
    account_id = await connect(signed_in)
    rows = by_subject(await changes(signed_in))
    sale = rows["Winter layers, 30% off"]
    body = await signed_in.get(f"/v1/messages/{sale['id']}/body")
    assert body.status_code == 200
    assert body.json()["html"] == "<html><body><h1>Sale</h1></body></html>"

    priya = rows["Pipeline review moved"]
    sent = await signed_in.post(
        "/v1/messages/send",
        json={
            "account_id": account_id,
            "to": ["priya@example.com"],
            "subject": "Re: Pipeline review moved",
            "body": "Thursday works.",
            "reply_to_id": priya["id"],
        },
    )
    assert sent.status_code == 200, sent.text
    raw, thread_id = FakeGmailClient.mailbox(EMAIL).sent[-1]
    mime = message_from_bytes(raw)
    assert mime["To"] == "priya@example.com"
    assert mime["From"] == EMAIL
    assert mime["In-Reply-To"].endswith("@fake.example>")
    assert thread_id == priya["thread_id"]
    assert "Thursday works." in mime.get_payload(decode=True).decode()


async def test_expired_history_falls_back_to_full_sync(signed_in):
    await connect(signed_in)
    first = await changes(signed_in)
    async with sessionmaker()() as session:
        account = (await session.execute(select(Account))).scalar_one()
        account.history_id = 1  # older than anything Gmail still has
        await session.commit()
    box = FakeGmailClient.mailbox(EMAIL)
    box.deliver("Leila <leila@example.com>", "Flights on the 22nd")
    await signed_in.post("/v1/sync/refresh")
    assert "Flights on the 22nd" in by_subject(await changes(signed_in, first["cursor"]))


async def test_disconnect_forgets_the_account(signed_in):
    account_id = await connect(signed_in)
    assert (await signed_in.delete(f"/v1/accounts/{account_id}")).status_code == 204
    payload = await changes(signed_in)
    assert payload["accounts"] == [] and payload["messages"] == []


async def test_revoked_grant_marks_the_account(signed_in, monkeypatch):
    await connect(signed_in)

    async def revoked(self, start_history_id):
        raise sync.oauth.ReauthRequired("invalid_grant")

    monkeypatch.setattr(FakeGmailClient, "list_history", revoked)
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    assert (await changes(signed_in))["accounts"][0]["status"] == "needs_reauth"
    # Reconnecting (same address) puts it back to ok and keeps the mail.
    monkeypatch.undo()
    await connect(signed_in)
    payload = await changes(signed_in)
    assert payload["accounts"][0]["status"] == "ok" and len(payload["messages"]) == 3


async def test_receiving_results_cached_without_raw_headers(signed_in, monkeypatch):
    await connect(signed_in)
    row = by_subject(await changes(signed_in))["Pipeline review moved"]
    original = FakeGmailClient.get_full

    async def with_trace(self, message_id):
        data = await original(self, message_id)
        data["payload"]["headers"][:0] = [
            {"name": "Received", "value": "by 2002:abcd::1 with SMTP; today"},
            {"name": "Received", "value": "from sender.test by mx.google.com with ESMTP; today"},
            {"name": "Authentication-Results", "value": "mx.google.com; spf=fail; dkim=none; dmarc=fail"},
        ]
        return data

    for reader in (with_trace, original):
        monkeypatch.setattr(FakeGmailClient, "get_full", reader)
        response = await signed_in.get(f"/v1/messages/{row['id']}/body")
        assert response.json()["authentication"] == {"spf": "fail", "dkim": "none", "dmarc": "fail"}
        assert "mx.google.com" not in response.text
