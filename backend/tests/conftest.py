"""Tests run against a real Postgres database (`mail_test`) with the fake Gmail, Outlook and iCloud mailboxes."""

import os

os.environ.update(
    APP_ENV="dev",
    DATABASE_URL=os.environ.get("TEST_DATABASE_URL", "postgresql+asyncpg://localhost/mail_test"),
    JWT_SECRET="test-secret-test-secret-test-secret-123",
    TOKEN_VAULT_KEY="Sm8xNXlJb2Q3dWQ5d0pZcVZ2a1V4b2xQZ2N0b1VNS0k=",
    DEV_LOGIN_CODE="letmein",
    GMAIL_CLIENT="fake",
    OUTLOOK_CLIENT="fake",
    ICLOUD_CLIENT="fake",
    PUBLIC_BASE_URL="http://testserver",
    GOOGLE_CLIENT_ID="",
    GOOGLE_CLIENT_SECRET="",
    GMAIL_PUBSUB_TOPIC="",
    GMAIL_PUBSUB_SUBSCRIPTION="",
)

import httpx  # noqa: E402
import pytest  # noqa: E402
import sqlalchemy as sa  # noqa: E402

from app.db import engine  # noqa: E402
from app.gmail.client import FakeGmailClient  # noqa: E402
from app.icloud import mailbox as icloud_mailbox  # noqa: E402
from app.icloud.imap import FakeImapServer  # noqa: E402
from app.outlook import mailbox as outlook_mailbox  # noqa: E402
from app.outlook.graph import FakeGraphClient  # noqa: E402
from app.main import app  # noqa: E402
from app.models import Base  # noqa: E402


@pytest.fixture(autouse=True)
async def fresh_database():
    async with engine().begin() as connection:
        await connection.run_sync(Base.metadata.drop_all)
        await connection.execute(sa.text("DROP SEQUENCE IF EXISTS change_seq"))
        await connection.execute(sa.text("CREATE SEQUENCE change_seq"))
        await connection.run_sync(Base.metadata.create_all)
    FakeGmailClient.mailboxes.clear()
    FakeGraphClient.boxes.clear()
    FakeImapServer.servers.clear()
    outlook_mailbox._roles_cache.clear()
    icloud_mailbox._listing.clear()
    icloud_mailbox._secrets.clear()
    yield


@pytest.fixture
async def client():
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as http:
        yield http


@pytest.fixture
async def signed_in(client):
    response = await client.post("/v1/auth/dev", json={"code": "letmein"})
    assert response.status_code == 200, response.text
    client.headers["Authorization"] = f"Bearer {response.json()['token']}"
    return client
