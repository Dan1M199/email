"""Compose (SPEC C7): multipart send with Bcc and attachments, provider drafts for all three providers,
recipient suggestions and Write with AI."""

import base64
import json
from email import message_from_bytes, policy

from app.config import get_settings
from app.gmail.client import FakeGmailClient
from app.icloud.imap import FakeImapServer
from app.main import app
from app.outlook.graph import FakeGraphClient
from tests.test_flow import EMAIL, by_subject, changes, connect
from tests.test_icloud import ICLOUD, connect_icloud
from tests.test_outlook import OUTLOOK, connect_outlook

PDF = b"%PDF-1.4 fake pipeline"
JPEG = b"\xff\xd8\xff\xe0fake-jpeg"


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


def parse(raw: bytes):
    return message_from_bytes(raw, policy=policy.default)


async def test_send_builds_alternative_with_files_and_bcc(signed_in):
    account_id = await connect(signed_in)
    priya = by_subject(await changes(signed_in))["Pipeline review moved"]
    draft = await signed_in.put("/v1/drafts", json={"account_id": account_id, "to": ["priya@example.com"], "subject": "x"})
    draft_id = draft.json()["draft_id"]
    sent = await signed_in.post("/v1/messages/send", json={
        "account_id": account_id,
        "to": ["priya@example.com"],
        "cc": ["leila@example.com"],
        "bcc": ["me@example.com"],
        "subject": "Re: Pipeline review moved",
        "body": "Thursday at 2 works.",
        "html": '<div style="font-family:Helvetica"><b>Thursday</b> at 2 works.<img src="cid:img1"></div>',
        "attachments": [
            {"filename": "Pipeline-Q4.pdf", "content_type": "application/pdf", "data": b64(PDF)},
            {"filename": "IMG_2041.jpg", "content_type": "image/jpeg", "data": b64(JPEG)},
            {"filename": "inline.jpg", "content_type": "image/jpeg", "data": b64(JPEG), "content_id": "img1"},
        ],
        "reply_to_id": priya["id"],
        "draft_id": draft_id,
    })
    assert sent.status_code == 200, sent.text
    box = FakeGmailClient.mailbox(EMAIL)
    raw, thread_id = box.sent[-1]
    mime = parse(raw)
    assert thread_id == priya["thread_id"]
    assert mime.get_content_type() == "multipart/mixed"
    assert mime["Bcc"] == "me@example.com" and mime["Cc"] == "leila@example.com"
    alternative = mime.get_payload()[0]
    assert alternative.get_content_type() == "multipart/alternative"
    text, related = alternative.get_payload()
    assert text.get_content().strip() == "Thursday at 2 works."
    assert related.get_content_type() == "multipart/related"
    html, inline = related.get_payload()
    assert "<b>Thursday</b>" in html.get_content() and inline["Content-ID"] == "<img1>"
    files = [part.get_filename() for part in mime.iter_attachments()]
    assert files == ["Pipeline-Q4.pdf", "IMG_2041.jpg"]
    assert next(mime.iter_attachments()).get_content() == PDF
    # Sending removes the draft it came from.
    assert draft_id not in box.drafts


async def test_plain_send_stays_single_part(signed_in):
    account_id = await connect(signed_in)
    sent = await signed_in.post("/v1/messages/send", json={
        "account_id": account_id, "to": ["priya@example.com"], "subject": "Hi", "body": "Plain.",
    })
    assert sent.status_code == 200
    mime = parse(FakeGmailClient.mailbox(EMAIL).sent[-1][0])
    assert mime.get_content_type() == "text/plain" and mime["Bcc"] is None


async def test_bad_attachment_is_refused(signed_in):
    account_id = await connect(signed_in)
    sent = await signed_in.post("/v1/messages/send", json={
        "account_id": account_id, "to": ["a@example.com"], "subject": "x", "body": "x",
        "attachments": [{"filename": "a.pdf", "data": "not base64!!"}],
    })
    assert sent.status_code == 422


async def test_gmail_draft_keeps_its_id(signed_in):
    account_id = await connect(signed_in)
    box = FakeGmailClient.mailbox(EMAIL)
    first = await signed_in.put("/v1/drafts", json={
        "account_id": account_id, "to": ["priya@example.com"], "subject": "Plan", "body": "Draft one",
        "html": "<p>Draft one</p>",
        "attachments": [{"filename": "a.pdf", "content_type": "application/pdf", "data": b64(PDF)}],
    })
    assert first.status_code == 200, first.text
    draft_id = first.json()["draft_id"]
    again = await signed_in.put("/v1/drafts", json={
        "account_id": account_id, "draft_id": draft_id, "to": ["priya@example.com"], "subject": "Plan", "body": "Draft two",
    })
    assert again.json()["draft_id"] == draft_id and len(box.drafts) == 1
    assert "Draft two" in parse(box.drafts[draft_id][0]).get_content()
    gone = await signed_in.delete(f"/v1/drafts/{account_id}", params={"draft_id": draft_id})
    assert gone.status_code == 204 and box.drafts == {}


async def test_outlook_draft_is_replaced(signed_in):
    account_id = await connect_outlook(signed_in)
    box = FakeGraphClient.mailbox(OUTLOOK)
    first = (await signed_in.put("/v1/drafts", json={"account_id": account_id, "subject": "One", "body": "a"})).json()
    second = (await signed_in.put("/v1/drafts", json={
        "account_id": account_id, "draft_id": first["draft_id"], "subject": "Two", "body": "b",
    })).json()
    assert second["draft_id"] != first["draft_id"]
    assert list(box.drafts) == [second["draft_id"]]
    assert parse(box.drafts[second["draft_id"]])["Subject"] == "Two"


async def test_icloud_draft_appends_and_bcc_stays_off_the_wire(signed_in):
    account_id = await connect_icloud(signed_in)
    server = FakeImapServer.get(ICLOUD)
    first = (await signed_in.put("/v1/drafts", json={"account_id": account_id, "subject": "Lunch plan", "body": "a"})).json()
    drafts = server.mailboxes["Drafts"].messages
    assert len(drafts) == 1 and "\\Draft" in next(iter(drafts.values())).flags
    second = (await signed_in.put("/v1/drafts", json={
        "account_id": account_id, "draft_id": first["draft_id"], "subject": "Lunch plan v2", "body": "b",
    })).json()
    assert len(drafts) == 1 and second["draft_id"] in next(iter(drafts.values())).raw.decode()
    assert server.find("Lunch plan")[0] == "Deleted Messages"

    sent = await signed_in.post("/v1/messages/send", json={
        "account_id": account_id, "to": ["priya@example.com"], "bcc": ["secret@example.com"],
        "subject": "Hi", "body": "Hello", "draft_id": second["draft_id"],
    })
    assert sent.status_code == 200, sent.text
    assert parse(server.sent[-1])["Bcc"] is None
    assert server.envelopes[-1] == ["priya@example.com", "secret@example.com"]
    assert drafts == {}


async def test_recent_contacts_rank_and_filter(signed_in):
    await connect(signed_in)
    box = FakeGmailClient.mailbox(EMAIL)
    box.deliver("Priya Patel <priya.p@example.com>", "Hello")
    box.deliver("No Reply <noreply@shop.example>", "Receipt")
    await signed_in.post("/v1/sync/refresh")
    everyone = (await signed_in.get("/v1/contacts/recent")).json()
    emails = [c["email"] for c in everyone]
    assert "noreply@shop.example" not in emails and EMAIL not in emails
    pri = (await signed_in.get("/v1/contacts/recent", params={"q": "pri"})).json()
    assert {c["email"] for c in pri} == {"priya@example.com", "priya.p@example.com"}
    assert {c["name"] for c in pri} == {"Priya Shah", "Priya Patel"}
    by_word = (await signed_in.get("/v1/contacts/recent", params={"q": "patel"})).json()
    assert [c["email"] for c in by_word] == ["priya.p@example.com"]


def events(text: str) -> list[tuple[str, dict]]:
    result = []
    for block in text.strip().split("\n\n"):
        lines = dict(line.split(": ", 1) for line in block.splitlines())
        result.append((lines["event"], json.loads(lines["data"])))
    return result


async def test_write_with_ai_needs_a_key(signed_in):
    account_id = await connect(signed_in)
    settings = get_settings().model_copy(update={"ai_client": "anthropic", "anthropic_api_key": ""})
    app.dependency_overrides[get_settings] = lambda: settings
    try:
        response = await signed_in.post("/v1/compose/draft", json={"prompt": "say yes", "from_account": account_id})
    finally:
        app.dependency_overrides.clear()
    assert response.status_code == 503 and response.json()["detail"] == "ai_not_configured"


async def test_write_with_ai_streams_the_fake_draft(signed_in):
    account_id = await connect(signed_in)
    priya = by_subject(await changes(signed_in))["Pipeline review moved"]
    settings = get_settings().model_copy(update={"ai_client": "fake"})
    app.dependency_overrides[get_settings] = lambda: settings
    try:
        response = await signed_in.post("/v1/compose/draft", json={
            "prompt": "tell her thursday 2pm works", "tone": "friendly", "from_account": account_id,
            "recipients": ["Priya Shah"], "subject": "Re: Pipeline review moved", "thread_message_ids": [priya["id"]],
        })
        assert response.status_code == 200 and response.headers["content-type"].startswith("text/event-stream")
        parsed = events(response.text)
        assert parsed[-1] == ("done", {})
        draft = "".join(data["text"] for kind, data in parsed if kind == "delta")
        assert draft.startswith("Hi Priya,\n\nTell her thursday 2pm works.")
        shorter = await signed_in.post("/v1/compose/draft", json={
            "prompt": "tell her thursday 2pm works", "from_account": account_id, "recipients": ["Priya Shah"],
            "refine": "shorter", "previous_draft": draft,
        })
        assert "".join(d["text"] for k, d in events(shorter.text) if k == "delta").count("\n\n") == 2
    finally:
        app.dependency_overrides.clear()


async def test_prompt_puts_the_thread_and_draft_in_context():
    from app.compose_ai import DraftRequest, user_message

    text = user_message(DraftRequest(
        prompt="make it shorter", tone="formal", sender_name="Dan Mir", sender_email="dan@example.com",
        recipients=["priya@example.com"], subject="Re: Deck", existing_body="Hi Priya, long text",
        thread=[("Priya <priya@example.com>", "Mon", "Can you send the deck?")],
    ))
    assert "<email_being_replied_to" in text and "Can you send the deck?" in text
    assert "<current_draft>\nHi Priya, long text\n</current_draft>" in text
    assert "Polite and professional" in text
