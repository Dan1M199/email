"""Sync worker: `python -m app.worker`.

- Gmail push: Gmail publishes to a Pub/Sub topic; this worker reads a *pull* subscription, so it needs no
  public URL (works on a laptop). Each notification triggers an incremental sync of that mailbox.
- Without Pub/Sub (or as a safety net with it), it polls every account.
- Wakes snoozed mail when it's due, and renews Gmail watches before they expire (7 days).
"""

import asyncio
import json
import logging
import signal

from sqlalchemy import select

from .config import Settings, get_settings
from .db import sessionmaker
from .gmail import sync
from .models import Account

log = logging.getLogger("worker")
SNOOZE_CHECK_SECONDS = 30
WATCH_CHECK_SECONDS = 3600


async def _accounts(email: str | None = None) -> list[Account]:
    async with sessionmaker()() as session:
        query = select(Account).where(Account.provider == "gmail", Account.status == "ok")
        if email is not None:
            query = query.where(Account.email == email)
        return list((await session.execute(query)).scalars())


async def _sync(account: Account, settings: Settings) -> None:
    try:
        await sync.sync_account(account.id, settings, wait=False)
    except Exception:  # noqa: BLE001 - one bad mailbox must not stop the others
        log.exception("sync failed for %s", account.email)


async def poll_loop(settings: Settings) -> None:
    interval = settings.gmail_fallback_poll_seconds if settings.gmail_pubsub_subscription else settings.gmail_poll_seconds
    while True:
        await asyncio.gather(*(_sync(account, settings) for account in await _accounts()))
        await asyncio.sleep(interval)


async def snooze_loop(settings: Settings) -> None:
    while True:
        try:
            woke = await sync.wake_snoozed(settings)
            if woke:
                log.info("woke %d snoozed messages", woke)
        except Exception:  # noqa: BLE001
            log.exception("snooze wake-up failed")
        await asyncio.sleep(SNOOZE_CHECK_SECONDS)


async def watch_loop(settings: Settings) -> None:
    while True:
        try:
            await sync.renew_watches(settings)
        except Exception:  # noqa: BLE001
            log.exception("watch renewal failed")
        await asyncio.sleep(WATCH_CHECK_SECONDS)


async def pubsub_loop(settings: Settings) -> None:
    """Streaming pull from GMAIL_PUBSUB_SUBSCRIPTION (credentials: Application Default Credentials)."""
    from google.cloud import pubsub_v1  # imported lazily: only needed when push is configured

    loop = asyncio.get_running_loop()
    queue: asyncio.Queue[str] = asyncio.Queue()

    def on_message(message: "pubsub_v1.subscriber.message.Message") -> None:
        try:
            email = json.loads(message.data.decode())["emailAddress"]
            loop.call_soon_threadsafe(queue.put_nowait, email)
        except (ValueError, KeyError):
            log.warning("ignored a Pub/Sub message that isn't a Gmail notification")
        message.ack()

    subscriber = pubsub_v1.SubscriberClient()
    future = subscriber.subscribe(settings.gmail_pubsub_subscription, callback=on_message)
    log.info("listening for Gmail push on %s", settings.gmail_pubsub_subscription)
    try:
        while True:
            emails = {await queue.get()}
            # Gmail often sends several notifications for one change; take them together.
            await asyncio.sleep(0.3)
            while not queue.empty():
                emails.add(queue.get_nowait())
            for email in emails:
                for account in await _accounts(email):
                    await _sync(account, settings)
    finally:
        future.cancel()
        subscriber.close()


async def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    settings = get_settings()
    if settings.gmail_client == "fake":
        log.warning("GMAIL_CLIENT=fake keeps mailboxes in the API process; the worker has nothing to sync")
    tasks = [
        asyncio.create_task(poll_loop(settings)),
        asyncio.create_task(snooze_loop(settings)),
        asyncio.create_task(watch_loop(settings)),
    ]
    if settings.gmail_pubsub_subscription:
        tasks.append(asyncio.create_task(pubsub_loop(settings)))
    else:
        log.info("no Pub/Sub subscription set; polling every %ss", settings.gmail_poll_seconds)

    stop = asyncio.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(sig, stop.set)
    await stop.wait()
    for task in tasks:
        task.cancel()


if __name__ == "__main__":
    asyncio.run(main())
