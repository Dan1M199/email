import base64

from app.gmail.parse import address, address_list, extract_body, row_fields


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode()


def test_addresses_and_encoded_words():
    assert address('"Priya Shah" <priya@example.com>') == {"name": "Priya Shah", "email": "priya@example.com"}
    assert address("=?UTF-8?B?Sm9zw6k=?= <jose@example.com>") == {"name": "José", "email": "jose@example.com"}
    assert address_list("a@x.com, Bo <b@y.com>") == [{"name": "", "email": "a@x.com"}, {"name": "Bo", "email": "b@y.com"}]
    assert address_list(None) == []


def test_row_fields():
    resource = {
        "id": "m1",
        "threadId": "t1",
        "labelIds": ["INBOX", "UNREAD"],
        "snippet": "Tom &amp; Jerry",
        "internalDate": "1765180800000",
        "payload": {
            "mimeType": "multipart/mixed",
            "headers": [
                {"name": "From", "value": "news@shop.example"},
                {"name": "Subject", "value": "=?utf-8?q?Caf=C3=A9_sale?="},
                {"name": "List-Unsubscribe", "value": "<https://shop.example/u>"},
            ],
            "parts": [{"mimeType": "application/pdf", "filename": "invoice.pdf"}],
        },
    }
    fields = row_fields(resource)
    assert fields.from_name == "news@shop.example"  # no display name: the address stands in
    assert fields.subject == "Café sale"
    assert fields.snippet == "Tom & Jerry"
    assert fields.has_attachments
    assert fields.list_unsubscribe == "<https://shop.example/u>"
    assert fields.received_at.year == 2025


async def test_body_keeps_html_and_inlines_cid_images():
    png = b"\x89PNG fake"
    resource = {
        "payload": {
            "mimeType": "multipart/related",
            "parts": [
                {
                    "mimeType": "multipart/alternative",
                    "parts": [
                        {
                            "mimeType": "text/plain",
                            "headers": [{"name": "Content-Type", "value": "text/plain; charset=iso-8859-1"}],
                            "body": {"data": b64("Ol\xe9".encode("latin-1"))},
                        },
                        {
                            "mimeType": "text/html",
                            "headers": [{"name": "Content-Type", "value": "text/html; charset=utf-8"}],
                            "body": {"data": b64(b'<p style="color:red">Hi <img src="cid:logo@x"></p>')},
                        },
                    ],
                },
                {
                    "mimeType": "image/png",
                    "filename": "logo.png",
                    "headers": [{"name": "Content-ID", "value": "<logo@x>"}],
                    "body": {"attachmentId": "att1"},
                },
            ],
        }
    }

    async def fetch(attachment_id: str) -> bytes:
        assert attachment_id == "att1"
        return png

    body = await extract_body(resource, fetch)
    assert body.text == "Olé"
    # The HTML is untouched apart from the inlined image.
    assert body.html.startswith('<p style="color:red">Hi <img src="data:image/png;base64,')
    assert "cid:" not in body.html
