"""iCloud parsing without a server: previews from truncated MIME, threads, bodies with inline images, and
the IMAP helpers that read COPYUID and BODYSTRUCTURE."""

import base64
from datetime import datetime, timezone

from imapclient.response_parser import parse_fetch_response

from app.icloud import parse
from app.icloud.imap import _expand, _has_attachment
from app.icloud.mailbox import decode_folder, encode_folder, provider_id, split_id

WHEN = datetime(2026, 12, 10, 9, 30, tzinfo=timezone.utc)

HEADER = (
    b"From: =?utf-8?q?Jos=C3=A9_Garc=C3=ADa?= <jose@example.com>\r\n"
    b"To: Dan <dan@icloud.com>, team@example.com\r\n"
    b"Subject: =?utf-8?b?Q2Fmw6kgb24gRnJpZGF5?=\r\n"
    b"Message-ID: <three@example.com>\r\n"
    b"References: <one@example.com> <two@example.com>\r\n"
    b"List-Unsubscribe: <https://example.com/u>\r\n"
    b"Content-Type: multipart/alternative; boundary=\"zz\"\r\n"
    b"\r\n"
)


def test_preview_from_a_truncated_base64_html_part():
    html = ("<html><head><style>p{color:red}</style></head><body><p>Caf&eacute; is "
            + "really " * 400 + "</p></body></html>").encode()
    encoded = base64.encodebytes(html)
    prefix = b"--zz\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + encoded
    fields = parse.row_fields(HEADER, prefix[:3001], WHEN, attachments=False)
    assert fields.from_name == "José García" and fields.from_email == "jose@example.com"
    assert fields.subject == "Café on Friday"
    assert fields.snippet.startswith("Café is really really")
    assert "color" not in fields.snippet and len(fields.snippet) <= parse.SNIPPET_LENGTH
    assert fields.to == [{"name": "Dan", "email": "dan@icloud.com"}, {"name": "", "email": "team@example.com"}]
    assert fields.thread_id == "<one@example.com>"
    assert fields.list_unsubscribe == "<https://example.com/u>"
    assert fields.received_at == WHEN


def test_preview_prefers_quoted_printable_plain_text():
    prefix = (
        b"--zz\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
        b"Na=C3=AFve =\r\nquestion: lunch?\r\n--zz\r\nContent-Type: text/html\r\n\r\n<p>ignored</p>\r\n--zz--"
    )
    assert parse.row_fields(HEADER, prefix, WHEN, False).snippet == "Naïve question: lunch?"


def test_body_inlines_cid_images():
    image = base64.b64encode(b"\x89PNG fake").decode()
    raw = (
        "From: a@example.com\r\nSubject: Pic\r\nContent-Type: multipart/related; boundary=\"r\"\r\n\r\n"
        "--r\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<img src=\"cid:logo@x\">\r\n"
        f"--r\r\nContent-Type: image/png\r\nContent-ID: <logo@x>\r\nContent-Transfer-Encoding: base64\r\n\r\n{image}\r\n"
        "--r--\r\n"
    ).encode()
    body, headers = parse.body(raw)
    assert body.html.startswith(f'<img src="data:image/png;base64,{image}">')
    assert headers["subject"] == "Pic"


def test_copyuid_sets_expand_in_order():
    assert _expand("5:7,9") == [5, 6, 7, 9]
    assert _expand("12") == [12]


def test_bodystructure_attachment_detection():
    with_pdf = parse_fetch_response([
        b'1 (UID 1 BODYSTRUCTURE (("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 12 1 NIL NIL NIL NIL)'
        b'("APPLICATION" "PDF" ("NAME" "bill.pdf") NIL NIL "BASE64" 2000 NIL ("ATTACHMENT" ("FILENAME" "bill.pdf")) NIL NIL)'
        b' "MIXED" ("BOUNDARY" "b") NIL NIL NIL))'
    ])
    plain = parse_fetch_response([
        b'2 (UID 2 BODYSTRUCTURE ("TEXT" "PLAIN" ("CHARSET" "utf-8") NIL NIL "7BIT" 12 1 NIL NIL NIL NIL))'
    ])
    assert _has_attachment(with_pdf[1][b"BODYSTRUCTURE"]) is True
    assert _has_attachment(plain[2][b"BODYSTRUCTURE"]) is False


def test_ids_round_trip():
    folder = encode_folder("Family/2026 & more")
    assert "/" not in folder and decode_folder(folder) == "Family/2026 & more"
    value = provider_id("Work: Clients", 1700, 42)
    assert split_id(value) == ("Work: Clients", 1700, 42)
