"""Folders (C2.2): the folder list with counts, folder pages for one account and across accounts,
moving mail out of Trash and Junk, label create/rename/delete, and account nicknames."""

from app.gmail.client import FakeGmailClient

from .test_flow import EMAIL, changes, connect

OTHER = "dan.work@gmail.com"


def fill(email: str) -> None:
    box = FakeGmailClient.mailbox(email)
    box.deliver("Priya Shah <priya@example.com>", f"Inbox for {email}")
    box.deliver("Me <me@example.com>", f"Sent from {email}", labels={"SENT"}, unread=False)
    box.deliver("Me <me@example.com>", f"Draft in {email}", labels={"DRAFT"}, unread=False)
    box.deliver("Spammer <x@spam.example>", f"Junk for {email}", labels={"SPAM"})
    box.deliver("Old <old@example.com>", f"Archived for {email}", labels=set(), unread=False)
    box.deliver("Gone <gone@example.com>", f"Trashed for {email}", labels={"TRASH"}, unread=False)


async def folder_ids(client, account_id: str) -> dict[str, dict]:
    response = await client.get(f"/v1/accounts/{account_id}/folders")
    assert response.status_code == 200, response.text
    return {folder["id"]: folder for folder in response.json()}


async def page(client, folder: str, **params) -> dict:
    response = await client.get(f"/v1/folders/{folder}/messages", params=params)
    assert response.status_code == 200, response.text
    return response.json()


def subjects(payload: dict) -> list[str]:
    return [message["subject"] for message in payload["messages"]]


async def test_folder_list_has_roles_in_order_with_counts(signed_in):
    fill(EMAIL)
    account_id = await connect(signed_in)
    folders = await folder_ids(signed_in, account_id)
    roles = [folder["role"] for folder in folders.values() if folder["role"]]
    assert roles == ["inbox", "starred", "snoozed", "sent", "drafts", "archive", "junk", "trash"]
    assert folders["inbox"]["unread"] == 1
    assert folders["drafts"]["total"] == 1
    assert folders["junk"]["unread"] == 1
    assert folders["archive"]["total"] is None


async def test_folder_pages_for_one_account_and_all(signed_in):
    fill(EMAIL)
    fill(OTHER)
    first = await connect(signed_in)
    await connect(signed_in, OTHER)

    sent = await page(signed_in, "sent", account_id=first)
    assert subjects(sent) == [f"Sent from {EMAIL}"]
    assert sent["messages"][0]["in_inbox"] is False
    assert sent["cursor"] is None

    assert subjects(await page(signed_in, "archive", account_id=first)) == [f"Archived for {EMAIL}"]
    assert subjects(await page(signed_in, "trash", account_id=first)) == [f"Trashed for {EMAIL}"]

    # All mail: the role across every account, newest first.
    combined = await page(signed_in, "junk")
    assert sorted(subjects(combined)) == sorted([f"Junk for {EMAIL}", f"Junk for {OTHER}"])

    # Folder mail never shows up in the inbox feed.
    feed = await changes(signed_in)
    assert {m["subject"] for m in feed["messages"]} == {f"Inbox for {EMAIL}", f"Inbox for {OTHER}"}

    # A label needs an account.
    assert (await signed_in.get("/v1/folders/Label_1/messages")).status_code == 422


async def test_folder_pages_page_through(signed_in):
    box = FakeGmailClient.mailbox(EMAIL)
    for number in range(25):
        box.deliver("Me <me@example.com>", f"Sent {number}", labels={"SENT"}, unread=False)
    account_id = await connect(signed_in)
    first = await page(signed_in, "sent", account_id=account_id, limit=10)
    assert len(first["messages"]) == 10 and first["cursor"]
    second = await page(signed_in, "sent", account_id=account_id, limit=10, cursor=first["cursor"])
    third = await page(signed_in, "sent", account_id=account_id, limit=10, cursor=second["cursor"])
    assert third["cursor"] is None
    seen = subjects(first) + subjects(second) + subjects(third)
    assert len(seen) == 25 == len(set(seen))


async def test_restore_from_trash_and_not_junk(signed_in):
    fill(EMAIL)
    await connect(signed_in)
    box = FakeGmailClient.mailbox(EMAIL)

    def labels(subject: str) -> set[str]:
        return next(m for m in box.messages.values() if m.headers["Subject"] == subject).label_ids

    trashed = (await page(signed_in, "trash"))["messages"][0]
    cursor = (await changes(signed_in))["cursor"]
    move = {"op": "move", "ids": [trashed["id"]], "label_id": "INBOX", "from_label_id": "TRASH"}
    assert (await signed_in.post("/v1/messages/actions", json=move)).status_code == 200
    assert "TRASH" not in labels(f"Trashed for {EMAIL}") and "INBOX" in labels(f"Trashed for {EMAIL}")
    # Restored mail joins the inbox feed.
    assert trashed["id"] in [m["id"] for m in (await changes(signed_in, cursor))["messages"]]
    # Undo puts it back in Trash.
    assert (await signed_in.post("/v1/messages/actions", json={**move, "op": "unmove"})).status_code == 200
    assert "TRASH" in labels(f"Trashed for {EMAIL}") and "INBOX" not in labels(f"Trashed for {EMAIL}")

    junk = (await page(signed_in, "junk"))["messages"][0]
    body = {"op": "move", "ids": [junk["id"]], "label_id": "INBOX", "from_label_id": "SPAM"}
    assert (await signed_in.post("/v1/messages/actions", json=body)).status_code == 200
    assert "SPAM" not in labels(f"Junk for {EMAIL}") and "INBOX" in labels(f"Junk for {EMAIL}")

    # Move to Archive from a label: the label goes, nothing is added.
    receipts = await FakeGmailClient(EMAIL).create_label("Receipts")
    inbox = [m for m in (await changes(signed_in))["messages"] if m["subject"] == f"Inbox for {EMAIL}"][0]
    await signed_in.post("/v1/messages/actions", json={"op": "move", "ids": [inbox["id"]], "label_id": receipts})
    archive = {"op": "move", "ids": [inbox["id"]], "label_id": "ARCHIVE", "from_label_id": receipts}
    assert (await signed_in.post("/v1/messages/actions", json=archive)).status_code == 200
    assert labels(f"Inbox for {EMAIL}") & {"INBOX", receipts} == set()

    # Labelling sent mail from the Sent folder keeps it in Sent.
    sent = (await page(signed_in, "sent"))["messages"][0]
    label = {"op": "move", "ids": [sent["id"]], "label_id": receipts, "from_label_id": "ARCHIVE"}
    assert (await signed_in.post("/v1/messages/actions", json=label)).status_code == 200
    assert {"SENT", receipts} <= labels(f"Sent from {EMAIL}")


async def test_label_create_rename_delete(signed_in):
    fill(EMAIL)
    account_id = await connect(signed_in)
    base = f"/v1/accounts/{account_id}/folders"

    created = await signed_in.post(base, json={"name": "Work"})
    assert created.status_code == 201, created.text
    work = next(folder for folder in created.json() if folder["path"] == "Work")
    nested = await signed_in.post(base, json={"name": "Clients", "parent_id": work["id"]})
    clients = next(folder for folder in nested.json() if folder["path"] == "Work/Clients")
    assert clients["parent_id"] == work["id"] and clients["name"] == "Clients"
    assert (await signed_in.post(base, json={"name": "Work"})).status_code == 409

    renamed = await signed_in.patch(f"{base}/{work['id']}", json={"name": "Job"})
    assert renamed.status_code == 200, renamed.text
    paths = {folder["path"] for folder in renamed.json()}
    assert {"Job", "Job/Clients"} <= paths and "Work/Clients" not in paths

    assert (await signed_in.patch(f"{base}/inbox", json={"name": "Nope"})).status_code == 422
    deleted = await signed_in.delete(f"{base}/{work['id']}")
    assert deleted.status_code == 200
    assert "Job" not in {folder["path"] for folder in deleted.json()}
    # Nested labels stay.
    assert "Job/Clients" in {folder["path"] for folder in deleted.json()}

    # The snooze label never shows as a folder.
    await signed_in.post(base, json={"name": "Mail app/Snoozed"})
    folders = await folder_ids(signed_in, account_id)
    assert "Mail app/Snoozed" not in {folder["path"] for folder in folders.values()}


async def test_account_nickname(signed_in):
    account_id = await connect(signed_in)
    response = await signed_in.patch(f"/v1/accounts/{account_id}", json={"nickname": " Work "})
    assert response.status_code == 200 and response.json()["nickname"] == "Work"
    assert (await changes(signed_in))["accounts"][0]["nickname"] == "Work"
    cleared = await signed_in.patch(f"/v1/accounts/{account_id}", json={"nickname": ""})
    assert cleared.json()["nickname"] is None
