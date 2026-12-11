"""Outlook end to end through the API with the fake Graph mailbox: connect, delta sync, actions, snooze,
folders, folder pages, body and send."""

import asyncio
from datetime import datetime, timedelta, timezone
from email import message_from_bytes
from urllib.parse import parse_qs, urlparse

from sqlalchemy import select

from app import providers
from app.config import get_settings
from app.db import sessionmaker
from app.models import Account, Message
from app.outlook.graph import FakeGraphClient
from app.routes import accounts as accounts_route

from .test_flow import by_subject, changes

OUTLOOK = "dan.test@outlook.com"


def fill(email: str = OUTLOOK):
    box = FakeGraphClient.mailbox(email)
    if not box.messages:
        box.deliver("Priya Shah <priya@example.com>", "Quarterly numbers", "Can you check slide 4?")
        box.deliver("Bank <alerts@bank.example>", "Payment received", unread=False)
        box.deliver(
            "Outdoor Supply <news@outdoor.example>", "Boots are back",
            html="<html><body><p>Boots</p></body></html>", list_unsubscribe="<https://outdoor.example/u>",
        )
        box.deliver("Me <me@outlook.com>", "Sent note", folder="sentitems", unread=False)
        box.deliver("Old <old@example.com>", "Filed away", folder="archive", unread=False, flagged=True)
    return box


async def connect_outlook(client, email: str = OUTLOOK) -> str:
    fill(email)
    started = await client.post("/v1/accounts/outlook/connect", json={"login_hint": email})
    assert started.status_code == 200, started.text
    callback = urlparse(started.json()["auth_url"])
    assert callback.path == "/oauth/microsoft/callback"
    back = await client.get(f"{callback.path}?{callback.query}", follow_redirects=False)
    params = parse_qs(urlparse(back.headers["location"]).query)
    assert params["status"] == ["ok"], params
    await asyncio.gather(*accounts_route._background)
    return params["account"][0]


async def act(client, op: str, ids: list[str], **extra) -> dict:
    response = await client.post("/v1/messages/actions", json={"op": op, "ids": ids, **extra})
    assert response.status_code == 200, response.text
    return response.json()


def find(box, subject: str):
    return next(m for m in box.messages.values() if m.subject == subject)


async def test_connect_syncs_the_inbox(signed_in):
    await connect_outlook(signed_in)
    payload = await changes(signed_in)
    assert [(a["provider"], a["email"]) for a in payload["accounts"]] == [("outlook", OUTLOOK)]
    rows = by_subject(payload)
    assert set(rows) == {"Quarterly numbers", "Payment received", "Boots are back"}
    priya = rows["Quarterly numbers"]
    assert priya["provider"] == "outlook"
    assert priya["from_name"] == "Priya Shah" and priya["from_email"] == "priya@example.com"
    assert priya["snippet"] == "Can you check slide 4?"
    assert priya["is_read"] is False and rows["Payment received"]["is_read"] is True


async def test_changes_in_outlook_reach_the_app(signed_in):
    await connect_outlook(signed_in)
    first = await changes(signed_in)
    rows = by_subject(first)
    box = FakeGraphClient.mailbox(OUTLOOK)

    # On another device: new mail, one read, one archived, one deleted.
    box.deliver("Marcus <marcus@example.com>", "Dinner Friday?", age_minutes=0)
    box.set_read(find(box, "Quarterly numbers").id, True)
    box.move(find(box, "Payment received").id, "archive")
    box.delete(find(box, "Boots are back").id)

    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    delta = await changes(signed_in, first["cursor"])
    updated = by_subject(delta)
    assert "Dinner Friday?" in updated
    assert updated["Quarterly numbers"]["is_read"] is True
    assert set(delta["removed"]) == {rows["Payment received"]["id"], rows["Boots are back"]["id"]}


async def test_expired_delta_starts_over_without_duplicates(signed_in):
    await connect_outlook(signed_in)
    first = await changes(signed_in)
    async with sessionmaker()() as session:
        account = (await session.execute(select(Account))).scalar_one()
        account.sync_state = {**account.sync_state, "delta": "https://expired.example/delta"}
        await session.commit()
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    again = await changes(signed_in, first["cursor"])
    assert again["removed"] == []
    async with sessionmaker()() as session:
        count = len((await session.execute(select(Message))).scalars().all())
    assert count == 3


async def test_actions_round_trip_to_outlook(signed_in):
    await connect_outlook(signed_in)
    rows = by_subject(await changes(signed_in))
    box = FakeGraphClient.mailbox(OUTLOOK)
    quarterly, payment, boots = (rows[s]["id"] for s in ("Quarterly numbers", "Payment received", "Boots are back"))

    await act(signed_in, "read", [quarterly])
    assert find(box, "Quarterly numbers").is_read is True
    await act(signed_in, "unread", [quarterly])
    assert find(box, "Quarterly numbers").is_read is False
    pinned = await act(signed_in, "pin", [quarterly])
    assert find(box, "Quarterly numbers").flagged is True and pinned["messages"][0]["is_pinned"] is True

    cursor = (await changes(signed_in))["cursor"]
    await act(signed_in, "archive", [payment])
    assert find(box, "Payment received").folder_id == box.well_known["archive"]
    assert (await changes(signed_in, cursor))["removed"] == [payment]
    await act(signed_in, "unarchive", [payment])
    assert find(box, "Payment received").folder_id == box.well_known["inbox"]

    await act(signed_in, "trash", [boots])
    assert find(box, "Boots are back").folder_id == box.well_known["deleteditems"]
    await act(signed_in, "untrash", [boots])
    assert find(box, "Boots are back").folder_id == box.well_known["inbox"]

    # Our own moves don't come back as "removed" on the next sync.
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    assert set(by_subject(await changes(signed_in))) >= {"Payment received", "Boots are back"}

    account_id = (await changes(signed_in))["accounts"][0]["id"]
    created = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "Receipts"})
    assert created.status_code == 201, created.text
    receipts = next(f["id"] for f in created.json() if f["name"] == "Receipts")
    await act(signed_in, "move", [payment], label_id=receipts)
    assert find(box, "Payment received").folder_id == receipts
    await act(signed_in, "unmove", [payment], label_id=receipts)
    assert find(box, "Payment received").folder_id == box.well_known["inbox"]
    labels = await signed_in.get(f"/v1/accounts/{account_id}/labels")
    assert labels.json() == [{"id": receipts, "name": "Receipts"}]


async def test_snooze_waits_in_a_folder_then_comes_back(signed_in):
    await connect_outlook(signed_in)
    rows = by_subject(await changes(signed_in))
    box = FakeGraphClient.mailbox(OUTLOOK)
    target = rows["Payment received"]
    until = datetime.now(timezone.utc) + timedelta(hours=3)
    await act(signed_in, "snooze", [target["id"]], until=until.isoformat())

    snooze_folder = next(fid for fid, f in box.folders.items() if f["displayName"] == get_settings().snooze_folder)
    assert find(box, "Payment received").folder_id == snooze_folder
    assert by_subject(await changes(signed_in))["Payment received"]["snoozed_until"] is not None

    # The inbox sync hears it left the inbox; it stays snoozed.
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    assert by_subject(await changes(signed_in))["Payment received"]["snoozed_until"] is not None

    async with sessionmaker()() as session:
        message = await session.get(Message, target["id"])
        message.snoozed_until = datetime.now(timezone.utc) - timedelta(minutes=1)
        await session.commit()
    assert await providers.wake_snoozed(get_settings()) == 1
    back = find(box, "Payment received")
    assert back.folder_id == box.well_known["inbox"] and back.is_read is False
    row = by_subject(await changes(signed_in))["Payment received"]
    assert row["snoozed_until"] is None and row["is_read"] is False


async def test_folders_and_pages(signed_in):
    account_id = await connect_outlook(signed_in)
    response = await signed_in.get(f"/v1/accounts/{account_id}/folders")
    assert response.status_code == 200, response.text
    folders = response.json()
    assert [f["role"] for f in folders if f["role"]] == [
        "inbox", "starred", "snoozed", "sent", "drafts", "archive", "junk", "trash"
    ]
    by_role = {f["role"]: f for f in folders if f["role"]}
    assert by_role["inbox"]["unread"] == 2 and by_role["inbox"]["total"] == 3
    assert by_role["sent"]["total"] == 1
    # Outbox is never shown.
    assert not any(f["name"] == "Outbox" for f in folders)

    sent = await signed_in.get("/v1/folders/sent/messages", params={"account_id": account_id})
    assert [m["subject"] for m in sent.json()["messages"]] == ["Sent note"]
    assert sent.json()["messages"][0]["in_inbox"] is False
    starred = await signed_in.get("/v1/folders/starred/messages", params={"account_id": account_id})
    assert [m["subject"] for m in starred.json()["messages"]] == ["Filed away"]

    # Nested folders, rename, duplicate names, delete.
    made = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "Work"})
    work = next(f for f in made.json() if f["name"] == "Work")
    nested = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "Clients", "parent_id": work["id"]})
    clients = next(f for f in nested.json() if f["name"] == "Clients")
    assert clients["parent_id"] == work["id"] and clients["path"] == "Work/Clients"
    again = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "Work"})
    assert again.status_code == 409 and again.json()["detail"] == "A folder with that name already exists"
    renamed = await signed_in.patch(f"/v1/accounts/{account_id}/folders/{work['id']}", json={"name": "Office"})
    assert any(f["path"] == "Office/Clients" for f in renamed.json())
    deleted = await signed_in.delete(f"/v1/accounts/{account_id}/folders/{work['id']}")
    assert deleted.status_code == 200
    assert not any(f["name"] in ("Office", "Clients") for f in deleted.json())
    assert (await signed_in.delete(f"/v1/accounts/{account_id}/folders/inbox")).status_code == 422


async def test_paging_a_long_folder(signed_in):
    account_id = await connect_outlook(signed_in)
    box = FakeGraphClient.mailbox(OUTLOOK)
    for n in range(25):
        box.deliver("Me <me@outlook.com>", f"Report {n:02d}", folder="sentitems", unread=False, age_minutes=n)
    seen: list[str] = []
    cursor = None
    while True:
        params = {"account_id": account_id, "limit": 10, **({"cursor": cursor} if cursor else {})}
        page = (await signed_in.get("/v1/folders/sent/messages", params=params)).json()
        seen += [m["subject"] for m in page["messages"]]
        cursor = page["cursor"]
        if not cursor:
            break
    assert len(seen) == 26 and seen[0] == "Report 00"


async def test_body_and_reply(signed_in):
    account_id = await connect_outlook(signed_in)
    rows = by_subject(await changes(signed_in))
    boots = rows["Boots are back"]
    body = await signed_in.get(f"/v1/messages/{boots['id']}/body")
    assert body.status_code == 200
    assert body.json()["html"] == "<html><body><p>Boots</p></body></html>"
    # The body brings the headers the list leaves out.
    assert by_subject(await changes(signed_in))["Boots are back"]["has_list_unsubscribe"] is True

    sent = await signed_in.post("/v1/messages/send", json={
        "account_id": account_id, "to": ["priya@example.com"], "subject": "Re: Quarterly numbers",
        "body": "Looks right.", "reply_to_id": rows["Quarterly numbers"]["id"],
    })
    assert sent.status_code == 200, sent.text
    mime = message_from_bytes(FakeGraphClient.mailbox(OUTLOOK).sent[0])
    assert mime["To"] == "priya@example.com" and mime["From"] == OUTLOOK
    assert mime["In-Reply-To"] == find(FakeGraphClient.mailbox(OUTLOOK), "Quarterly numbers").internet_id
