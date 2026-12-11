"""iCloud end to end through the API with the fake IMAP server: password connect, UID-based sync, moves
that change UIDs, snooze, folders, pages, body, send and a revoked password."""

import asyncio
from datetime import datetime, timedelta, timezone
from email import message_from_bytes

from sqlalchemy import select

from app import providers
from app.config import get_settings
from app.db import sessionmaker
from app.icloud.imap import FakeImapServer
from app.models import Account, Message
from app.routes import accounts as accounts_route

from .test_flow import by_subject, changes, connect
from .test_outlook import connect_outlook

ICLOUD = "dan.test@icloud.com"
PASSWORD = FakeImapServer.PASSWORD


def fill(email: str = ICLOUD) -> FakeImapServer:
    server = FakeImapServer.get(email)
    if not any(state.messages for state in server.mailboxes.values()):
        server.deliver("Priya Shah <priya@example.com>", "Lunch next week", "Thursday works?\r\nP.")
        server.deliver("Apple <no_reply@email.apple.com>", "Your receipt", unread=False)
        server.deliver(
            "Outdoor Supply <news@outdoor.example>", "Snow gear",
            html="<html><body><b>Snow</b></body></html>", text="Snow gear is here",
            list_unsubscribe="<mailto:leave@outdoor.example>",
        )
        server.deliver("Me <dan.test@icloud.com>", "Sent hello", mailbox="Sent Messages", unread=False)
        server.deliver("Old <old@example.com>", "Archived thing", mailbox="Archive", unread=False, flagged=True)
    return server


async def connect_icloud(client, email: str = ICLOUD, password: str = PASSWORD) -> str:
    fill(email)
    response = await client.post("/v1/accounts/icloud/connect", json={"email": email, "password": password})
    assert response.status_code == 200, response.text
    await asyncio.gather(*accounts_route._background)
    return response.json()["id"]


async def act(client, op: str, ids: list[str], **extra) -> dict:
    response = await client.post("/v1/messages/actions", json={"op": op, "ids": ids, **extra})
    assert response.status_code == 200, response.text
    return response.json()


async def provider_ids() -> dict[str, str]:
    async with sessionmaker()() as session:
        return {m.subject: m.provider_id for m in (await session.execute(select(Message))).scalars()}


async def test_wrong_password_is_refused_plainly(signed_in):
    fill()
    response = await signed_in.post("/v1/accounts/icloud/connect", json={"email": ICLOUD, "password": "my-apple-password"})
    assert response.status_code == 422
    assert "app-specific password" in response.json()["detail"]
    assert (await changes(signed_in))["accounts"] == []


async def test_connect_syncs_the_inbox(signed_in):
    await connect_icloud(signed_in)
    payload = await changes(signed_in)
    assert [(a["provider"], a["email"], a["status"]) for a in payload["accounts"]] == [("icloud", ICLOUD, "ok")]
    rows = by_subject(payload)
    assert set(rows) == {"Lunch next week", "Your receipt", "Snow gear"}
    lunch = rows["Lunch next week"]
    assert lunch["from_name"] == "Priya Shah" and lunch["snippet"] == "Thursday works? P."
    assert lunch["is_read"] is False and rows["Your receipt"]["is_read"] is True
    assert rows["Snow gear"]["snippet"] == "Snow gear is here"
    assert rows["Snow gear"]["has_list_unsubscribe"] is True


async def test_changes_in_icloud_reach_the_app(signed_in):
    await connect_icloud(signed_in)
    first = await changes(signed_in)
    rows = by_subject(first)
    server = FakeImapServer.get(ICLOUD)

    # On the iPhone's Mail app: new mail, one read and flagged, one archived.
    server.deliver("Marcus <marcus@example.com>", "Hike Sunday?")
    _, lunch_uid = server.find("Lunch next week")
    server.mailboxes["INBOX"].messages[lunch_uid].flags |= {"\\Seen", "\\Flagged"}
    server.move_out("INBOX", server.find("Your receipt")[1], "Archive")

    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    delta = await changes(signed_in, first["cursor"])
    updated = by_subject(delta)
    assert "Hike Sunday?" in updated
    assert updated["Lunch next week"]["is_read"] is True and updated["Lunch next week"]["is_pinned"] is True
    assert delta["removed"] == [rows["Your receipt"]["id"]]


async def test_renumbered_inbox_comes_back_once(signed_in):
    await connect_icloud(signed_in)
    first = await changes(signed_in)
    FakeImapServer.get(ICLOUD).reset_validity("INBOX")
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    after = await changes(signed_in)
    assert sorted(by_subject(after)) == ["Lunch next week", "Snow gear", "Your receipt"]
    delta = await changes(signed_in, first["cursor"])
    assert len(delta["removed"]) == 3


async def test_actions_follow_the_moving_uid(signed_in):
    await connect_icloud(signed_in)
    rows = by_subject(await changes(signed_in))
    server = FakeImapServer.get(ICLOUD)
    lunch, receipt, snow = (rows[s]["id"] for s in ("Lunch next week", "Your receipt", "Snow gear"))

    await act(signed_in, "read", [lunch])
    mailbox, uid = server.find("Lunch next week")
    assert "\\Seen" in server.mailboxes[mailbox].messages[uid].flags
    await act(signed_in, "pin", [lunch])
    assert "\\Flagged" in server.mailboxes[mailbox].messages[uid].flags
    await act(signed_in, "unread", [lunch])
    assert "\\Seen" not in server.mailboxes[mailbox].messages[uid].flags

    cursor = (await changes(signed_in))["cursor"]
    before = (await provider_ids())["Your receipt"]
    await act(signed_in, "archive", [receipt])
    assert server.find("Your receipt")[0] == "Archive"
    after = (await provider_ids())["Your receipt"]
    assert after.startswith("Archive:") and after != before
    assert (await changes(signed_in, cursor))["removed"] == [receipt]

    # Undo goes back to the inbox with yet another UID, and a sync doesn't make a second copy.
    await act(signed_in, "unarchive", [receipt])
    assert server.find("Your receipt")[0] == "INBOX"
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    async with sessionmaker()() as session:
        receipts = (await session.execute(select(Message).where(Message.subject == "Your receipt"))).scalars().all()
    assert len(receipts) == 1 and receipts[0].in_inbox and not receipts[0].gone

    await act(signed_in, "trash", [snow])
    assert server.find("Snow gear")[0] == "Deleted Messages"
    await act(signed_in, "untrash", [snow])
    assert server.find("Snow gear")[0] == "INBOX"

    account_id = (await changes(signed_in))["accounts"][0]["id"]
    created = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "Trips"})
    trips = next(f["id"] for f in created.json() if f["name"] == "Trips")
    await act(signed_in, "move", [snow], label_id=trips)
    assert server.find("Snow gear")[0] == "Trips"
    await act(signed_in, "unmove", [snow], label_id=trips)
    assert server.find("Snow gear")[0] == "INBOX"


async def test_snooze_waits_in_a_folder_then_comes_back(signed_in):
    await connect_icloud(signed_in)
    rows = by_subject(await changes(signed_in))
    server = FakeImapServer.get(ICLOUD)
    target = rows["Your receipt"]
    until = datetime.now(timezone.utc) + timedelta(hours=2)
    await act(signed_in, "snooze", [target["id"]], until=until.isoformat())
    assert server.find("Your receipt")[0] == get_settings().snooze_folder

    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    assert by_subject(await changes(signed_in))["Your receipt"]["snoozed_until"] is not None

    async with sessionmaker()() as session:
        message = await session.get(Message, target["id"])
        message.snoozed_until = datetime.now(timezone.utc) - timedelta(minutes=1)
        await session.commit()
    assert await providers.wake_snoozed(get_settings()) == 1
    mailbox, uid = server.find("Your receipt")
    assert mailbox == "INBOX" and "\\Seen" not in server.mailboxes[mailbox].messages[uid].flags
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    row = by_subject(await changes(signed_in))["Your receipt"]
    assert row["snoozed_until"] is None and row["is_read"] is False
    async with sessionmaker()() as session:
        assert len((await session.execute(select(Message).where(Message.subject == "Your receipt"))).scalars().all()) == 1


async def test_folders_and_pages(signed_in):
    account_id = await connect_icloud(signed_in)
    folders = (await signed_in.get(f"/v1/accounts/{account_id}/folders")).json()
    assert [f["role"] for f in folders if f["role"]] == [
        "inbox", "starred", "snoozed", "sent", "drafts", "archive", "junk", "trash"
    ]
    by_role = {f["role"]: f for f in folders if f["role"]}
    assert by_role["inbox"]["unread"] == 2 and by_role["inbox"]["total"] == 3
    assert by_role["archive"]["total"] == 1

    sent = await signed_in.get("/v1/folders/sent/messages", params={"account_id": account_id})
    assert [m["subject"] for m in sent.json()["messages"]] == ["Sent hello"]
    starred = await signed_in.get("/v1/folders/starred/messages", params={"account_id": account_id})
    assert [m["subject"] for m in starred.json()["messages"]] == ["Archived thing"]

    made = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "Family & Photos?"})
    assert made.status_code == 201, made.text
    family = next(f for f in made.json() if f["name"] == "Family & Photos?")
    # Folder IDs stay URL-safe whatever the name.
    assert "/" not in family["id"] and " " not in family["id"]
    nested = await signed_in.post(f"/v1/accounts/{account_id}/folders", json={"name": "2026", "parent_id": family["id"]})
    child = next(f for f in nested.json() if f["name"] == "2026")
    assert child["parent_id"] == family["id"]
    page = await signed_in.get(f"/v1/folders/{child['id']}/messages", params={"account_id": account_id})
    assert page.status_code == 200 and page.json()["messages"] == []

    blocked = await signed_in.delete(f"/v1/accounts/{account_id}/folders/{family['id']}")
    assert blocked.status_code == 409 and "empty folders" in blocked.json()["detail"]
    renamed = await signed_in.patch(f"/v1/accounts/{account_id}/folders/{family['id']}", json={"name": "Family"})
    assert {f["path"] for f in renamed.json() if f["role"] is None} == {"Family", "Family/2026"}
    child_id = next(f["id"] for f in renamed.json() if f["name"] == "2026")
    assert (await signed_in.delete(f"/v1/accounts/{account_id}/folders/{child_id}")).status_code == 200


async def test_flagged_pages_across_inbox_and_archive(signed_in):
    account_id = await connect_icloud(signed_in)
    server = FakeImapServer.get(ICLOUD)
    for n in range(7):
        server.deliver("Me <me@example.com>", f"Flag inbox {n}", flagged=True, age_minutes=n * 2)
        server.deliver("Me <me@example.com>", f"Flag archive {n}", mailbox="Archive", flagged=True, age_minutes=n * 2 + 1)
    seen: list[str] = []
    cursor = None
    for _ in range(10):
        params = {"account_id": account_id, "limit": 10, **({"cursor": cursor} if cursor else {})}
        page = (await signed_in.get("/v1/folders/starred/messages", params=params)).json()
        seen += [m["subject"] for m in page["messages"]]
        cursor = page["cursor"]
        if not cursor:
            break
    assert len(seen) == len(set(seen)) == 15


async def test_body_send_and_sent_copy(signed_in):
    account_id = await connect_icloud(signed_in)
    rows = by_subject(await changes(signed_in))
    body = await signed_in.get(f"/v1/messages/{rows['Snow gear']['id']}/body")
    assert body.status_code == 200, body.text
    assert body.json() == {"html": "<html><body><b>Snow</b></body></html>", "text": "Snow gear is here"}

    sent = await signed_in.post("/v1/messages/send", json={
        "account_id": account_id, "to": ["priya@example.com"], "subject": "Re: Lunch next week",
        "body": "Thursday it is.", "reply_to_id": rows["Lunch next week"]["id"],
    })
    assert sent.status_code == 200, sent.text
    server = FakeImapServer.get(ICLOUD)
    mime = message_from_bytes(server.sent[0])
    assert mime["From"] == ICLOUD and mime["In-Reply-To"]
    assert server.find("Re: Lunch next week")[0] == "Sent Messages"


async def test_revoked_password_needs_sign_in_again(signed_in):
    await connect_icloud(signed_in)
    from app.icloud import mailbox as icloud_mailbox

    FakeImapServer.get(ICLOUD).password = "revoked"
    icloud_mailbox.forget((await changes(signed_in))["accounts"][0]["id"])
    assert (await signed_in.post("/v1/sync/refresh")).status_code == 204
    assert (await changes(signed_in))["accounts"][0]["status"] == "needs_reauth"
    # Signing in again with a new app-specific password brings it back.
    FakeImapServer.get(ICLOUD).password = "wxyz-wxyz-wxyz-wxyz"
    again = await signed_in.post("/v1/accounts/icloud/connect", json={"email": ICLOUD, "password": "wxyz-wxyz-wxyz-wxyz"})
    assert again.status_code == 200 and again.json()["status"] == "ok"


async def test_all_mail_has_all_three_accounts(signed_in):
    await connect(signed_in)
    await connect_outlook(signed_in)
    await connect_icloud(signed_in)
    payload = await changes(signed_in)
    assert sorted(a["provider"] for a in payload["accounts"]) == ["gmail", "icloud", "outlook"]
    assert {m["provider"] for m in payload["messages"]} == {"gmail", "icloud", "outlook"}
    # Sent across every account, newest first.
    sent = (await signed_in.get("/v1/folders/sent/messages")).json()["messages"]
    assert {m["provider"] for m in sent} == {"icloud", "outlook"}
    async with sessionmaker()() as session:
        assert len((await session.execute(select(Account))).scalars().all()) == 3
