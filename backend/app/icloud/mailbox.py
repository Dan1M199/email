"""iCloud Mail as a folder mailbox for the shared engine (app/folder_sync.py), over IMAP.

A message's provider ID is "mailbox:uidvalidity:uid". IMAP gives a moved message a new UID in its new
mailbox; our own moves read it from COPYUID (UIDPLUS) and the engine follows it. Folder IDs the app sees
are the mailbox names, base64url-encoded so they can sit in a URL path.
"""

import asyncio
import base64
import copy
import json
import logging
import time
import uuid
from collections.abc import Callable
from email.message import EmailMessage
from email.policy import SMTP
from email.utils import getaddresses
from typing import Any, TypeVar

from .. import crypto
from ..common import FolderNotEmpty, FolderNotFound, ReauthRequired, mark_needs_reauth
from ..config import Settings
from ..db import sessionmaker
from ..gmail.parse import Body
from ..models import Account, ProviderToken
from ..remote import InboxChanges, Remote, RemoteFolder
from . import parse
from .imap import FakeImap, FakeImapServer, ImapConnection, ImapError, Meta, open_real, pool, send_smtp

log = logging.getLogger(__name__)
T = TypeVar("T")
INBOX = "INBOX"
# Special-use flags (RFC 6154), then the names iCloud and others use.
ROLE_FLAGS = {"sent": "\\Sent", "drafts": "\\Drafts", "archive": "\\Archive", "junk": "\\Junk", "trash": "\\Trash"}
ROLE_NAMES = {
    "sent": ["Sent Messages", "Sent", "Sent Items"],
    "drafts": ["Drafts"],
    "archive": ["Archive"],
    "junk": ["Junk", "Spam", "Junk E-mail"],
    "trash": ["Deleted Messages", "Trash", "Deleted Items"],
}
CACHE_SECONDS = 600
_listing: dict[uuid.UUID, tuple[float, list[tuple[tuple[str, ...], str, str]]]] = {}
_secrets: dict[uuid.UUID, tuple[str, str]] = {}


def encode_folder(name: str) -> str:
    return "mb-" + base64.urlsafe_b64encode(name.encode()).decode().rstrip("=")


def decode_folder(folder_id: str) -> str:
    if not folder_id.startswith("mb-"):
        raise FolderNotFound(folder_id)
    data = folder_id.removeprefix("mb-")
    try:
        return base64.urlsafe_b64decode(data + "=" * (-len(data) % 4)).decode()
    except ValueError as error:
        raise FolderNotFound(folder_id) from error


def provider_id(mailbox: str, validity: int, uid: int) -> str:
    return f"{mailbox}:{validity}:{uid}"


def split_id(value: str) -> tuple[str, int, int]:
    mailbox, validity, uid = value.rsplit(":", 2)
    return mailbox, int(validity), int(uid)


def forget(account_id: uuid.UUID) -> None:
    """Drops the cached password, folder list and open connection (reconnect, disconnect)."""
    _secrets.pop(account_id, None)
    _listing.pop(account_id, None)
    pool.forget(str(account_id))


def _remote(mailbox: str, validity: int, uid: int, flags: tuple[str, ...], meta: Meta | None) -> Remote:
    fields = parse.row_fields(meta.header, meta.prefix, meta.internaldate, meta.attachments) if meta else None
    return Remote(
        provider_id=provider_id(mailbox, validity, uid),
        folder_id=encode_folder(mailbox),
        is_read="\\Seen" in flags,
        is_flagged="\\Flagged" in flags,
        fields=fields,
    )


class ICloudMailbox:
    service = "iCloud"

    def __init__(self, account_id: uuid.UUID, email_address: str, login: str, settings: Settings):
        self.account_id = account_id
        self.email = email_address
        self.login = login
        self.settings = settings
        self.fake = settings.fake("icloud")

    @classmethod
    def for_account(cls, account: Account, settings: Settings) -> "ICloudMailbox":
        login = (account.sync_state or {}).get("login") or account.email
        return cls(account.id, account.email, login, settings)

    # MARK: Connection

    async def _password(self) -> str:
        cached = _secrets.get(self.account_id)
        if cached and cached[0] == self.login:
            return cached[1]
        async with sessionmaker()() as session:
            token = await session.get(ProviderToken, self.account_id)
            if token is None:
                raise ReauthRequired("no password")
            password = crypto.decrypt(token.refresh_token) or ""
        _secrets[self.account_id] = (self.login, password)
        return password

    def _opener(self, password: str) -> Callable[[], ImapConnection]:
        if self.fake:
            return lambda: FakeImap(FakeImapServer.get(self.email), self.login, password)
        settings = self.settings
        return lambda: open_real(settings.icloud_imap_host, settings.icloud_imap_port, self.login, password)

    async def _run(self, work: Callable[[ImapConnection], T]) -> T:
        password = await self._password()
        try:
            return await asyncio.to_thread(pool.run, str(self.account_id), self._opener(password), work)
        except ReauthRequired:
            forget(self.account_id)
            await mark_needs_reauth(self.account_id)
            raise

    async def _mailboxes(self) -> list[tuple[tuple[str, ...], str, str]]:
        cached = _listing.get(self.account_id)
        if cached and time.monotonic() - cached[0] < CACHE_SECONDS:
            return cached[1]
        listing = await self._run(lambda conn: conn.list_mailboxes())
        _listing[self.account_id] = (time.monotonic(), listing)
        return listing

    def _forget_listing(self) -> None:
        _listing.pop(self.account_id, None)

    async def _delimiter(self) -> str:
        listing = await self._mailboxes()
        return next((delimiter for _, delimiter, _ in listing if delimiter), "/")

    async def _role_names(self) -> dict[str, str]:
        listing = await self._mailboxes()
        names = {name for _, _, name in listing}
        roles = {"inbox": INBOX}
        for role, flag in ROLE_FLAGS.items():
            flagged = next((name for flags, _, name in listing if flag in flags), None)
            fallback = next((name for name in ROLE_NAMES[role] if name in names), None)
            if flagged or fallback:
                roles[role] = flagged or fallback  # type: ignore[assignment]
        return roles

    async def roles(self) -> dict[str, str]:
        return {role: encode_folder(name) for role, name in (await self._role_names()).items()}

    async def folders(self) -> list[RemoteFolder]:
        listing = await self._mailboxes()
        role_of = {name: role for role, name in (await self._role_names()).items()}
        names = {name for _, _, name in listing}
        selectable = [name for flags, _, name in listing if "\\Noselect" not in flags and "\\NonExistent" not in flags]

        def counts(conn: ImapConnection) -> dict[str, tuple[int, int]]:
            result = {}
            for name in selectable:
                try:
                    result[name] = conn.status(name)
                except Exception:  # noqa: BLE001 - a folder that can't be counted still shows
                    log.warning("STATUS failed for an iCloud folder")
            return result

        status = await self._run(counts)
        folders = []
        for _, delimiter, name in listing:
            parent = name.rsplit(delimiter, 1)[0] if delimiter and delimiter in name else None
            messages, unseen = status.get(name, (None, None))
            folders.append(RemoteFolder(
                id=encode_folder(name),
                name=name.rsplit(delimiter, 1)[-1] if delimiter else name,
                parent_id=encode_folder(parent) if parent in names else None,
                role=role_of.get(name),
                unread=unseen,
                total=messages,
            ))
        return folders

    # MARK: Sync

    async def sync_inbox(self, state: dict[str, Any], known: set[str], limit: int) -> InboxChanges:
        def work(conn: ImapConnection) -> tuple[int, int, list[Remote], list[str]]:
            validity, uidnext = conn.select(INBOX, readonly=True)
            current = conn.search(["ALL"])
            present = set(current)
            prefix = f"{INBOX}:{validity}:"
            known_uids = {split_id(pid)[2] for pid in known if pid.startswith(prefix)}
            # Inbox rows from before a renumbering (UIDVALIDITY changed) are gone; their mail comes back as new.
            gone = [pid for pid in known if pid.startswith(f"{INBOX}:") and not pid.startswith(prefix)]
            gone += [prefix + str(uid) for uid in known_uids - present]
            if state.get("uidvalidity") == validity:
                arrivals = [uid for uid in current if uid >= int(state.get("uidnext", 0))]
            else:
                arrivals = current[-limit:] if limit else current
            new = [uid for uid in arrivals if uid not in known_uids]
            meta = conn.fetch_meta(new)
            flags = conn.fetch_flags(sorted(known_uids & present))
            upserts = [_remote(INBOX, validity, uid, item.flags, item) for uid, item in meta.items()]
            upserts += [_remote(INBOX, validity, uid, item, None) for uid, item in flags.items()]
            return validity, uidnext, upserts, gone

        validity, uidnext, upserts, gone = await self._run(work)
        return InboxChanges(upserts=upserts, gone=gone, state={**state, "uidvalidity": validity, "uidnext": uidnext})

    async def page(self, folder_id: str | None, token: str | None, limit: int) -> tuple[list[Remote], str | None]:
        if folder_id is None:
            return await self._flagged_page(token, limit)
        mailbox = decode_folder(folder_id)
        before = int(token) if token else None

        def work(conn: ImapConnection) -> tuple[list[Remote], str | None]:
            validity, _ = conn.select(mailbox, readonly=True)
            uids = sorted(conn.search(["ALL"]), reverse=True)
            if before is not None:
                uids = [uid for uid in uids if uid < before]
            take, more = uids[:limit], len(uids) > limit
            meta = conn.fetch_meta(take)
            remotes = [_remote(mailbox, validity, uid, meta[uid].flags, meta[uid]) for uid in take if uid in meta]
            remotes.sort(key=lambda r: r.fields.received_at if r.fields else 0, reverse=True)
            return remotes, str(take[-1]) if more and take else None

        try:
            return await self._run(work)
        except ImapError as error:
            raise FolderNotFound(folder_id) from error

    async def _flagged_page(self, token: str | None, limit: int) -> tuple[list[Remote], str | None]:
        """Flagged mail from the Inbox and Archive (IMAP can't search across mailboxes), newest first."""
        names = await self._role_names()
        boxes = [names["inbox"]] + ([names["archive"]] if "archive" in names else [])
        cursor: dict[str, int | None] = json.loads(token) if token else {box: None for box in boxes}

        def work(conn: ImapConnection) -> tuple[list[Remote], str | None]:
            # Each mailbox newest first by UID; merged by date, so what a page takes from a mailbox is
            # always a run from its top and the next page starts below the last UID taken.
            queues: dict[str, list[Remote]] = {}
            more: dict[str, bool] = {}
            for box, before in cursor.items():
                validity, _ = conn.select(box, readonly=True)
                uids = sorted(conn.search(["FLAGGED"]), reverse=True)
                if before is not None:
                    uids = [uid for uid in uids if uid < before]
                take = uids[:limit]
                more[box] = len(uids) > limit
                meta = conn.fetch_meta(take)
                queues[box] = [_remote(box, validity, uid, meta[uid].flags, meta[uid]) for uid in take if uid in meta]
            kept: list[Remote] = []
            last: dict[str, int] = {}
            while len(kept) < limit and any(queues.values()):
                box = max(
                    (b for b, queue in queues.items() if queue),
                    key=lambda b: queues[b][0].fields.received_at if queues[b][0].fields else 0,
                )
                remote = queues[box].pop(0)
                kept.append(remote)
                last[box] = split_id(remote.provider_id)[2]
            next_cursor: dict[str, int | None] = {
                box: last.get(box, cursor[box]) for box in cursor if queues[box] or more[box]
            }
            return kept, json.dumps(next_cursor) if next_cursor else None

        return await self._run(work)

    # MARK: Actions

    @staticmethod
    def _by_mailbox(provider_ids: list[str]) -> dict[str, list[tuple[str, int, int]]]:
        groups: dict[str, list[tuple[str, int, int]]] = {}
        for pid in provider_ids:
            mailbox, validity, uid = split_id(pid)
            groups.setdefault(mailbox, []).append((pid, validity, uid))
        return groups

    async def _store(self, provider_ids: list[str], flag: str, add: bool) -> None:
        groups = self._by_mailbox(provider_ids)

        def work(conn: ImapConnection) -> None:
            for mailbox, items in groups.items():
                validity, _ = conn.select(mailbox, readonly=False)
                uids = [uid for _, v, uid in items if v == validity]
                if uids:
                    conn.set_flags(uids, [flag], add)

        await self._run(work)

    async def set_read(self, provider_ids: list[str], read: bool) -> None:
        await self._store(provider_ids, "\\Seen", read)

    async def set_flagged(self, provider_ids: list[str], flagged: bool) -> None:
        await self._store(provider_ids, "\\Flagged", flagged)

    async def move(self, provider_ids: list[str], folder_id: str) -> dict[str, str]:
        destination = decode_folder(folder_id)
        groups = self._by_mailbox(provider_ids)

        def work(conn: ImapConnection) -> dict[str, str]:
            moved: dict[str, str] = {}
            for mailbox, items in groups.items():
                validity, _ = conn.select(mailbox, readonly=False)
                current = [(pid, uid) for pid, v, uid in items if v == validity]
                if not current:
                    continue
                new_validity, mapping = conn.move([uid for _, uid in current], destination)
                for pid, uid in current:
                    if uid in mapping:
                        moved[pid] = provider_id(destination, new_validity, mapping[uid])
                    else:
                        # TODO: without UIDPLUS the new UID is unknown; the row keeps its old ID until a sync.
                        log.warning("iCloud didn't report where a moved message went")
            return moved

        return await self._run(work)

    async def create_folder(self, name: str, parent_id: str | None) -> str:
        full = f"{decode_folder(parent_id)}{await self._delimiter()}{name}" if parent_id else name
        await self._run(lambda conn: conn.create(full))
        self._forget_listing()
        return encode_folder(full)

    async def rename_folder(self, folder_id: str, name: str) -> None:
        old = decode_folder(folder_id)
        delimiter = await self._delimiter()
        parent = old.rsplit(delimiter, 1)[0] if delimiter in old else None
        new = f"{parent}{delimiter}{name}" if parent else name
        await self._run(lambda conn: conn.rename(old, new))
        self._forget_listing()

    async def delete_folder(self, folder_id: str) -> None:
        name = decode_folder(folder_id)
        delimiter = await self._delimiter()
        listing = await self._mailboxes()
        if any(other.startswith(name + delimiter) for _, _, other in listing):
            raise FolderNotEmpty(name)

        def work(conn: ImapConnection) -> None:
            messages, _ = conn.status(name)
            if messages:
                raise FolderNotEmpty(name)
            conn.delete(name)

        await self._run(work)
        self._forget_listing()

    # MARK: Body and send

    async def body(self, provider_id_value: str) -> tuple[Body, dict[str, str]]:
        mailbox, validity, uid = split_id(provider_id_value)

        def work(conn: ImapConnection) -> bytes:
            current, _ = conn.select(mailbox, readonly=True)
            raw = conn.fetch_raw(uid) if current == validity else None
            if raw is None:
                raise ImapError("That email is no longer in this folder")
            return raw

        return parse.body(await self._run(work))

    async def send(self, mime: EmailMessage) -> None:
        # SMTP and IMAP APPEND both want CRLF line endings. Bcc goes on the envelope only; the Sent copy
        # keeps the header, as Apple Mail's does.
        raw = mime.as_bytes(policy=SMTP)
        headers = mime.get_all("To", []) + mime.get_all("Cc", []) + mime.get_all("Bcc", [])
        recipients = [address for _, address in getaddresses(headers) if address]
        if mime["Bcc"] is not None:
            envelope = copy.copy(mime)
            del envelope["Bcc"]
            outgoing_raw = envelope.as_bytes(policy=SMTP)
        else:
            outgoing_raw = raw
        password = await self._password()
        if self.fake:
            server = FakeImapServer.get(self.email)
            server.sent.append(outgoing_raw)
            server.envelopes.append(recipients)
        else:
            settings = self.settings
            await asyncio.to_thread(
                send_smtp, settings.icloud_smtp_host, settings.icloud_smtp_port, self.login, password, outgoing_raw,
                self.email, recipients,
            )
        # iCloud's SMTP doesn't file a copy in Sent; Apple Mail appends one itself, so we do too.
        sent = (await self._role_names()).get("sent")
        if sent:
            try:
                await self._run(lambda conn: conn.append(sent, raw, True))
            except Exception:  # noqa: BLE001 - it went out; the Sent copy is a nicety
                log.warning("couldn't file the sent copy in iCloud")

    async def save_draft(self, mime: EmailMessage) -> str:
        """IMAP APPEND to Drafts, flagged \\Draft. The Message-ID is the draft's ID."""
        drafts = (await self._role_names()).get("drafts")
        if not drafts:
            raise ImapError("This iCloud account has no Drafts mailbox")
        raw = mime.as_bytes(policy=SMTP)
        message_id = str(mime["Message-ID"])

        def work(conn: ImapConnection) -> None:
            conn.append(drafts, raw, True)
            conn.select(drafts, readonly=False)
            uids = conn.search(["HEADER", "Message-ID", message_id])
            if uids:
                conn.set_flags(uids, ["\\Draft"], True)

        await self._run(work)
        return message_id

    async def delete_draft(self, draft_id: str) -> None:
        roles = await self._role_names()
        drafts, trash = roles.get("drafts"), roles.get("trash")
        if not drafts:
            return

        def work(conn: ImapConnection) -> None:
            conn.select(drafts, readonly=False)
            uids = conn.search(["HEADER", "Message-ID", draft_id])
            if not uids:
                return
            if trash:
                conn.move(uids, trash)
            else:
                conn.set_flags(uids, ["\\Deleted"], True)

        await self._run(work)
