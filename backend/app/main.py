"""API process: `uvicorn app.main:app`. The sync worker runs separately: `python -m app.worker`."""

import logging

from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel

from .config import get_settings
from .gmail.client import FakeGmailClient
from .routes import accounts, auth, messages

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")

app = FastAPI(title="Mail backend", version="0.3.0")
app.include_router(auth.router)
app.include_router(accounts.router)
app.include_router(messages.router)


@app.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok"}


class FakeDelivery(BaseModel):
    to: str
    sender: str = "Sam Rivera <sam@example.com>"
    subject: str = "New message"
    text: str = "Hello"
    html: str | None = None


@app.post("/dev/fake-gmail/deliver", include_in_schema=False)
async def fake_deliver(body: FakeDelivery) -> dict[str, str]:
    """Drops a message into a fake Gmail mailbox (APP_ENV=dev, GMAIL_CLIENT=fake only)."""
    settings = get_settings()
    if not (settings.is_dev and settings.gmail_client == "fake"):
        raise HTTPException(status.HTTP_404_NOT_FOUND)
    message_id = FakeGmailClient.mailbox(body.to).deliver(
        body.sender, body.subject, body.text[:120], html=body.html, text=body.text
    )
    return {"id": message_id}
