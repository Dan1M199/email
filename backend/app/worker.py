"""Sync worker: `python -m app.worker`.

- Gmail push: Gmail publishes to a Pub/Sub topic; this worker reads a *pull* subscription, so it needs no
  public URL (works on a laptop). Each notification triggers an incremental sync of that mailbox.
- iCloud push: one IMAP IDLE connection per iCloud account (a thread each); any change in the inbox
  triggers a sync of that account.
- Outlook, and every account as a safety net: polling (Graph change notifications need a public HTTPS
  URL; TODO(spec) once the backend is hosted, SPEC A2).
- Wakes snoozed mail when it's due, and renews Gmail watches before they expire (7 days).
"""

import asyncio
import json
import logging
import signal
import threading
import time
import uuid
from collections.abc import Callable

from sqlalchemy import select

from . import crypto, providers
from .ask.index import index_loop
from .common import ReauthRequired
from .config import Settings, get_settings
from .db import sessionmaker
from .gmail import sync as gmail
from .models import Account, ProviderToken

log = logging.getLogger("worker")
SNOOZE_CHECK_SECONDS = 30
WATCH_CHECK_SECONDS = 3600
IDLE_ROSTER_SECONDS = 60
IDLE_CHECK_SECONDS = 30
# RFC 2177: re-issue IDLE before 29 minutes.
IDLE_RENEW_SECONDS = 25 * 60


async def _accounts(provider: str, email: str | None = None) -> list[Account]:
    async with sessionmaker()() as session:
        query = select(Account).where(Account.provider == provider, Account.status == "ok")
        if email is not None:
            query = query.where(Account.email == email)
        return list((await session.execute(query)).scalars())


async def _sync(account_id: uuid.UUID, settings: Settings) -> None:
    try:
        await providers.sync_account(account_id, settings, wait=False)
    except Exception:  # noqa: BLE001 - one bad mailbox must not stop the others
        log.exception("sync failed for account %s", account_id)


def poll_interval(provider: str, settings: Settings) -> int:
    if provider == "gmail":
        return settings.gmail_fallback_poll_seconds if settings.gmail_pubsub_subscription else settings.gmail_poll_seconds
    if provider == "outlook":
        return settings.outlook_poll_seconds
    return settings.icloud_poll_seconds


async def poll_loop(provider: str, settings: Settings) -> None:
    interval = poll_interval(provider, settings)
    while True:
        await asyncio.gather(*(_sync(account.id, settings) for account in await _accounts(provider)))
        await asyncio.sleep(interval)


async def snooze_loop(settings: Settings) -> None:
    while True:
        try:
            woke = await providers.wake_snoozed(settings)
            if woke:
                log.info("woke %d snoozed messages", woke)
        except Exception:  # noqa: BLE001
            log.exception("snooze wake-up failed")
        await asyncio.sleep(SNOOZE_CHECK_SECONDS)


async def watch_loop(settings: Settings) -> None:
    while True:
        try:
            await gmail.renew_watches(settings)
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
                for account in await _accounts("gmail", email):
                    await _sync(account.id, settings)
    finally:
        future.cancel()
        subscriber.close()


# MARK: - iCloud IDLE


def _idle(
    account_id: uuid.UUID, login: str, password: str, settings: Settings,
    notify: Callable[[uuid.UUID], None], stop: threading.Event,
) -> None:
    """Holds an IDLE on the account's INBOX until `stop`; reconnects with backoff after errors."""
    from .icloud.imap import open_real

    backoff = 5.0
    while not stop.is_set():
        connection = None
        try:
            connection = open_real(settings.icloud_imap_host, settings.icloud_imap_port, login, password)
            client = connection.client
            client.select_folder("INBOX", readonly=True)
            client.idle()
            started = time.monotonic()
            backoff = 5.0
            while not stop.is_set():
                if client.idle_check(timeout=IDLE_CHECK_SECONDS):
                    client.idle_done()
                    notify(account_id)
                    client.idle()
                    started = time.monotonic()
                elif time.monotonic() - started > IDLE_RENEW_SECONDS:
                    client.idle_done()
                    client.noop()
                    client.idle()
                    started = time.monotonic()
            client.idle_done()
        except ReauthRequired:
            # The sync marks the account; the roster stops this thread.
            notify(account_id)
            stop.wait(300)
        except Exception as error:  # noqa: BLE001 - network drops are normal; come back
            log.warning("iCloud IDLE dropped (%s); retrying in %.0fs", type(error).__name__, backoff)
            stop.wait(backoff)
            backoff = min(backoff * 2, 300)
        finally:
            if connection is not None:
                connection.logout()


async def icloud_idle_loop(settings: Settings) -> None:
    """Keeps one IDLE thread per connected iCloud account and syncs an account when its inbox changes."""
    loop = asyncio.get_running_loop()
    queue: asyncio.Queue[uuid.UUID] = asyncio.Queue()
    running: dict[uuid.UUID, tuple[threading.Event, threading.Thread]] = {}

    def notify(account_id: uuid.UUID) -> None:
        loop.call_soon_threadsafe(queue.put_nowait, account_id)

    async def roster() -> None:
        while True:
            accounts = {account.id: account for account in await _accounts("icloud")}
            for account_id in list(running):
                if account_id not in accounts:
                    running.pop(account_id)[0].set()
            for account_id, account in accounts.items():
                if account_id in running:
                    continue
                async with sessionmaker()() as session:
                    token = await session.get(ProviderToken, account_id)
                if token is None:
                    continue
                login = (account.sync_state or {}).get("login") or account.email
                stop = threading.Event()
                thread = threading.Thread(
                    target=_idle,
                    args=(account_id, login, crypto.decrypt(token.refresh_token) or "", settings, notify, stop),
                    name=f"idle-{account_id}",
                    daemon=True,
                )
                thread.start()
                running[account_id] = (stop, thread)
                log.info("watching an iCloud inbox with IDLE")
            await asyncio.sleep(IDLE_ROSTER_SECONDS)

    roster_task = asyncio.create_task(roster())
    try:
        while True:
            changed = {await queue.get()}
            # A new message often arrives as EXISTS + RECENT + FETCH; take them together.
            await asyncio.sleep(0.5)
            while not queue.empty():
                changed.add(queue.get_nowait())
            for account_id in changed:
                await _sync(account_id, settings)
    finally:
        roster_task.cancel()
        for stop, _ in running.values():
            stop.set()


async def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    settings = get_settings()
    tasks = [asyncio.create_task(snooze_loop(settings)), asyncio.create_task(watch_loop(settings))]
    tasks.append(asyncio.create_task(index_loop(settings)))
    if settings.apns_key_file:
        from .push_worker import push_loop
        tasks.append(asyncio.create_task(push_loop(settings)))
    for provider in ("gmail", "outlook", "icloud"):
        if settings.fake(provider):
            # Fake mailboxes live in the API process; this process would see them empty.
            log.warning("%s uses the fake mailbox; the worker leaves it to the API", provider)
            continue
        tasks.append(asyncio.create_task(poll_loop(provider, settings)))
    if settings.gmail_pubsub_subscription and not settings.fake("gmail"):
        tasks.append(asyncio.create_task(pubsub_loop(settings)))
    else:
        log.info("no Pub/Sub subscription set; Gmail polls every %ss", settings.gmail_poll_seconds)
    if not settings.fake("icloud"):
        tasks.append(asyncio.create_task(icloud_idle_loop(settings)))

    stop = asyncio.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(sig, stop.set)
    await stop.wait()
    for task in tasks:
        task.cancel()


if __name__ == "__main__":
    asyncio.run(main())
