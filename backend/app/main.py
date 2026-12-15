"""API process: `uvicorn app.main:app`. The sync worker runs separately: `python -m app.worker`."""

import logging

from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel

from .config import get_settings
from .gmail.client import FakeGmailClient
from .icloud.imap import FakeImapServer
from .outlook.graph import FakeGraphClient
from .routes import accounts, ask, auth, compose, messages, devices

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")

app = FastAPI(title="Paper Mail backend", version="0.4.0")
app.include_router(auth.router)
app.include_router(ask.router)
app.include_router(accounts.router)
app.include_router(messages.router)
app.include_router(compose.router)
app.include_router(devices.router)


@app.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok"}


class FakeDelivery(BaseModel):
    to: str
    sender: str = "Sam Rivera <sam@example.com>"
    subject: str = "New message"
    text: str = "Hello"
    html: str | None = None


@app.post("/dev/fake/{provider}/deliver", include_in_schema=False)
async def fake_deliver(provider: str, body: FakeDelivery) -> dict[str, str]:
    """Drops a message into a fake mailbox (APP_ENV=dev and that provider's client set to "fake")."""
    settings = get_settings()
    if provider not in ("gmail", "outlook", "icloud") or not settings.is_dev or not settings.fake(provider):
        raise HTTPException(status.HTTP_404_NOT_FOUND)
    if provider == "gmail":
        message_id = FakeGmailClient.mailbox(body.to).deliver(
            body.sender, body.subject, body.text[:120], html=body.html, text=body.text
        )
    elif provider == "outlook":
        message_id = FakeGraphClient.mailbox(body.to).deliver(
            body.sender, body.subject, body.text[:120], html=body.html, text=body.text, age_minutes=0
        )
    else:
        message_id = str(FakeImapServer.get(body.to).deliver(body.sender, body.subject, body.text, html=body.html))
    return {"id": message_id}


@app.post("/dev/fake-gmail/deliver", include_in_schema=False)
async def fake_gmail_deliver(body: FakeDelivery) -> dict[str, str]:
    return await fake_deliver("gmail", body)
