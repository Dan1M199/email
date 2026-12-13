"""IMAP (and SMTP) for iCloud Mail, signed in with an app-specific password, plus an in-memory fake.

`ImapConnection` is a small blocking surface over one IMAP session (imapclient). The adapter runs it in a
worker thread, one connection per account kept open between calls (`pool`).
"""

import email.utils
import itertools
import logging
import smtplib
import ssl
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime, timezone
from email.parser import BytesParser
from email.policy import compat32
from typing import Any, Protocol, TypeVar

from ..common import FolderExists, ProviderError, ReauthRequired

log = logging.getLogger(__name__)
T = TypeVar("T")
# The body prefix fetched with each row, enough for a preview past the MIME preamble.
PREVIEW_BYTES = 12288
FETCH_CHUNK = 100
IDLE_SECONDS = 25 * 60


class ImapError(ProviderError):
    service = "iCloud"


@dataclass
class Meta:
    flags: tuple[str, ...]
    internaldate: datetime
    header: bytes
    prefix: bytes
    attachments: bool


class ImapConnection(Protocol):
    def list_mailboxes(self) -> list[tuple[tuple[str, ...], str, str]]: ...
    def select(self, mailbox: str, readonly: bool) -> tuple[int, int]: ...
    def search(self, criteria: list[Any]) -> list[int]: ...
    def fetch_meta(self, uids: list[int]) -> dict[int, Meta]: ...
    def fetch_flags(self, uids: list[int]) -> dict[int, tuple[str, ...]]: ...
    def fetch_raw(self, uid: int) -> bytes | None: ...
    def set_flags(self, uids: list[int], flags: list[str], add: bool) -> None: ...
    def move(self, uids: list[int], destination: str) -> tuple[int, dict[int, int]]:
        """Moves the messages; returns the destination's UIDVALIDITY and each one's new UID."""
        ...

    def create(self, name: str) -> None: ...
    def rename(self, old: str, new: str) -> None: ...
    def delete(self, name: str) -> None: ...
    def status(self, name: str) -> tuple[int, int]: ...
    def append(self, mailbox: str, raw: bytes, seen: bool) -> None: ...
    def noop(self) -> None: ...
    def logout(self) -> None: ...


def _text(value: Any) -> str:
    return value.decode(errors="replace") if isinstance(value, bytes) else str(value)


def _expand(uid_set: str) -> list[int]:
    """"5:7,9" → [5, 6, 7, 9] (COPYUID sets list UIDs in matching order)."""
    result: list[int] = []
    for part in uid_set.split(","):
        start, _, end = part.partition(":")
        if end:
            low, high = int(start), int(end)
            step = 1 if high >= low else -1
            result += list(range(low, high + step, step))
        elif start:
            result.append(int(start))
    return result


def _has_attachment(structure: Any) -> bool:
    """Any part marked as an attachment in a BODYSTRUCTURE (imapclient's nested tuples)."""
    if not isinstance(structure, (tuple, list)):
        return False
    for item in structure:
        if isinstance(item, (tuple, list)) and item and isinstance(item[0], bytes):
            if item[0].lower() == b"attachment":
                return True
        if isinstance(item, (tuple, list)) and _has_attachment(item):
            return True
    return False


# MARK: - imapclient


class RealImap:
    """One logged-in session. Raises ReauthRequired when the password is refused."""

    def __init__(self, host: str, port: int, username: str, password: str):
        from imapclient import IMAPClient
        from imapclient.exceptions import LoginError

        self.client = IMAPClient(host, port=port, ssl=True, timeout=60)
        self.client.normalise_times = False
        try:
            self.client.login(username, password)
        except LoginError as error:
            raise ReauthRequired(str(error)) from error
        self.capabilities = {_text(c).upper() for c in self.client.capabilities()}
        self._selected: tuple[str, bool] | None = None

    def list_mailboxes(self) -> list[tuple[tuple[str, ...], str, str]]:
        return [
            (tuple(_text(flag) for flag in flags), _text(delimiter or "/"), _text(name))
            for flags, delimiter, name in self.client.list_folders()
        ]

    def select(self, mailbox: str, readonly: bool) -> tuple[int, int]:
        info = self.client.select_folder(mailbox, readonly=readonly)
        self._selected = (mailbox, readonly)
        return int(info.get(b"UIDVALIDITY", 0)), int(info.get(b"UIDNEXT", 0))

    def search(self, criteria: list[Any]) -> list[int]:
        return sorted(int(uid) for uid in self.client.search(criteria))

    def fetch_meta(self, uids: list[int]) -> dict[int, Meta]:
        result: dict[int, Meta] = {}
        for start in range(0, len(uids), FETCH_CHUNK):
            chunk = uids[start:start + FETCH_CHUNK]
            data = self.client.fetch(chunk, [
                b"FLAGS", b"INTERNALDATE", b"BODYSTRUCTURE", b"BODY.PEEK[HEADER]", f"BODY.PEEK[TEXT]<0.{PREVIEW_BYTES}>".encode(),
            ])
            for uid, item in data.items():
                prefix = next((value for key, value in item.items() if key.startswith(b"BODY[TEXT]")), b"") or b""
                date = item.get(b"INTERNALDATE") or datetime.now(timezone.utc)
                if date.tzinfo is None:
                    date = date.replace(tzinfo=timezone.utc)
                result[int(uid)] = Meta(
                    flags=tuple(_text(flag) for flag in item.get(b"FLAGS", ())),
                    internaldate=date,
                    header=item.get(b"BODY[HEADER]") or b"",
                    prefix=prefix,
                    attachments=_has_attachment(item.get(b"BODYSTRUCTURE")),
                )
        return result

    def fetch_flags(self, uids: list[int]) -> dict[int, tuple[str, ...]]:
        result: dict[int, tuple[str, ...]] = {}
        for start in range(0, len(uids), 1000):
            for uid, item in self.client.fetch(uids[start:start + 1000], [b"FLAGS"]).items():
                result[int(uid)] = tuple(_text(flag) for flag in item.get(b"FLAGS", ()))
        return result

    def fetch_raw(self, uid: int) -> bytes | None:
        data = self.client.fetch([uid], [b"BODY.PEEK[]"])
        item = data.get(uid)
        return item.get(b"BODY[]") if item else None

    def set_flags(self, uids: list[int], flags: list[str], add: bool) -> None:
        if add:
            self.client.add_flags(uids, flags, silent=True)
        else:
            self.client.remove_flags(uids, flags, silent=True)

    def _copyuid(self) -> tuple[int, dict[int, int]]:
        """COPYUID response codes (UIDPLUS) left by the last COPY or MOVE: the destination's UIDVALIDITY,
        and old UID → new UID."""
        validity, mapping = 0, {}
        for raw in self.client._imap.untagged_responses.pop("COPYUID", []):  # noqa: SLF001 - imaplib keeps them here
            parts = _text(raw).split()
            if len(parts) == 3:
                validity = int(parts[0])
                mapping.update(zip(_expand(parts[1]), _expand(parts[2])))
        return validity, mapping

    def move(self, uids: list[int], destination: str) -> tuple[int, dict[int, int]]:
        self.client._imap.untagged_responses.pop("COPYUID", None)  # noqa: SLF001
        if "MOVE" in self.capabilities:
            self.client.move(uids, destination)
            return self._copyuid()
        self.client.copy(uids, destination)
        validity, mapping = self._copyuid()
        self.client.add_flags(uids, [b"\\Deleted"], silent=True)
        if "UIDPLUS" in self.capabilities:
            self.client.uid_expunge(uids)
        else:
            self.client.expunge()
        return validity, mapping

    def create(self, name: str) -> None:
        from imapclient.exceptions import IMAPClientError

        try:
            self.client.create_folder(name)
        except IMAPClientError as error:
            if "exist" in str(error).lower():
                raise FolderExists(name) from error
            raise

    def rename(self, old: str, new: str) -> None:
        from imapclient.exceptions import IMAPClientError

        try:
            self.client.rename_folder(old, new)
        except IMAPClientError as error:
            if "exist" in str(error).lower():
                raise FolderExists(new) from error
            raise

    def delete(self, name: str) -> None:
        if self._selected and self._selected[0] == name:
            # Can't delete the mailbox we're in; step back to the inbox (UNSELECT isn't everywhere).
            self.select("INBOX", readonly=True)
        self.client.delete_folder(name)

    def status(self, name: str) -> tuple[int, int]:
        info = self.client.folder_status(name, [b"MESSAGES", b"UNSEEN"])
        return int(info.get(b"MESSAGES", 0)), int(info.get(b"UNSEEN", 0))

    def append(self, mailbox: str, raw: bytes, seen: bool) -> None:
        self.client.append(mailbox, raw, flags=[b"\\Seen"] if seen else [])

    def noop(self) -> None:
        self.client.noop()

    def logout(self) -> None:
        try:
            self.client.logout()
        except Exception:  # noqa: BLE001 - already gone
            pass


def login_names(email_address: str) -> list[str]:
    """iCloud takes the full address; some setups only take the part before @ (Apple's own advice)."""
    local, _, domain = email_address.partition("@")
    names = [email_address]
    if domain.lower() in ("icloud.com", "me.com", "mac.com"):
        names.append(local)
    return names


def open_real(host: str, port: int, login: str, password: str) -> RealImap:
    return RealImap(host, port, login, password)


def find_login(host: str, port: int, email_address: str, password: str) -> str:
    """The user name iCloud accepts with this password. Raises ReauthRequired if none does."""
    last: ReauthRequired | None = None
    for name in login_names(email_address):
        try:
            open_real(host, port, name, password).logout()
            return name
        except ReauthRequired as error:
            last = error
    raise last or ReauthRequired("refused")


def send_smtp(host: str, port: int, login: str, password: str, raw: bytes, sender: str, recipients: list[str]) -> None:
    with smtplib.SMTP(host, port, timeout=60) as smtp:
        smtp.starttls(context=ssl.create_default_context())
        try:
            smtp.login(login, password)
        except smtplib.SMTPAuthenticationError as error:
            raise ReauthRequired(str(error)) from error
        smtp.sendmail(sender, recipients, raw)


# MARK: - Fake


@dataclass
class FakeImapMessage:
    raw: bytes
    flags: set[str]
    internaldate: datetime


@dataclass
class FakeMailboxState:
    uidvalidity: int
    uidnext: int = 1
    messages: dict[int, FakeImapMessage] = field(default_factory=dict)
    special: str | None = None


class FakeImapServer:
    """One fake iCloud account: mailboxes with UIDs that change when mail moves, like the real thing."""

    servers: dict[str, "FakeImapServer"] = {}
    PASSWORD = "abcd-efgh-ijkl-mnop"

    def __init__(self, email_address: str):
        self.email = email_address
        self.password = self.PASSWORD
        self.delimiter = "/"
        self.mailboxes: dict[str, FakeMailboxState] = {}
        self.sent: list[bytes] = []
        # SMTP envelope recipients of each sent message (Bcc shows only here).
        self.envelopes: list[list[str]] = []
        self._validity = itertools.count(1000)
        for name, special in (
            ("INBOX", None), ("Sent Messages", "\\Sent"), ("Drafts", "\\Drafts"), ("Archive", "\\Archive"),
            ("Junk", "\\Junk"), ("Deleted Messages", "\\Trash"),
        ):
            self.mailboxes[name] = FakeMailboxState(next(self._validity), special=special)

    @classmethod
    def get(cls, email_address: str) -> "FakeImapServer":
        if email_address not in cls.servers:
            cls.servers[email_address] = FakeImapServer(email_address)
        return cls.servers[email_address]

    def deliver(
        self,
        sender: str,
        subject: str,
        text: str = "Hello",
        *,
        mailbox: str = "INBOX",
        unread: bool = True,
        flagged: bool = False,
        html: str | None = None,
        list_unsubscribe: str | None = None,
        age_minutes: int | None = None,
    ) -> int:
        """Adds a message and returns its UID."""
        state = self.mailboxes[mailbox]
        number = sum(len(box.messages) for box in self.mailboxes.values()) + len(self.sent) + 1
        message_id = f"<icloud-{number}-{time.monotonic_ns()}@fake.example>"
        lines = [
            f"From: {sender}",
            f"To: {self.email}",
            f"Subject: {subject}",
            f"Date: {email.utils.formatdate()}",
            f"Message-ID: {message_id}",
            "MIME-Version: 1.0",
        ]
        if list_unsubscribe:
            lines.append(f"List-Unsubscribe: {list_unsubscribe}")
        if html is None:
            lines += ["Content-Type: text/plain; charset=utf-8", "", text]
        else:
            lines += [
                'Content-Type: multipart/alternative; boundary="b1"', "",
                "--b1", "Content-Type: text/plain; charset=utf-8", "", text,
                "--b1", "Content-Type: text/html; charset=utf-8", "", html,
                "--b1--",
            ]
        received = datetime.now(timezone.utc).replace(microsecond=0)
        if age_minutes is not None:
            from datetime import timedelta

            received -= timedelta(minutes=age_minutes)
        flags = set() if unread else {"\\Seen"}
        if flagged:
            flags.add("\\Flagged")
        return self.add(mailbox, "\r\n".join(lines).encode(), flags, received)

    def add(self, mailbox: str, raw: bytes, flags: set[str], when: datetime | None = None) -> int:
        state = self.mailboxes[mailbox]
        uid = state.uidnext
        state.uidnext += 1
        state.messages[uid] = FakeImapMessage(raw, set(flags), when or datetime.now(timezone.utc).replace(microsecond=0))
        return uid

    def move_out(self, source: str, uid: int, destination: str) -> int:
        """Another device moves the message."""
        message = self.mailboxes[source].messages.pop(uid)
        return self.add(destination, message.raw, message.flags, message.internaldate)

    def reset_validity(self, mailbox: str) -> None:
        """The server renumbers a mailbox (UIDVALIDITY changes)."""
        state = self.mailboxes[mailbox]
        old = sorted(state.messages.items())
        state.uidvalidity = next(self._validity)
        state.messages, state.uidnext = {}, 1
        for _, message in old:
            self.add(mailbox, message.raw, message.flags, message.internaldate)

    def find(self, subject: str) -> tuple[str, int]:
        for name, state in self.mailboxes.items():
            for uid, message in state.messages.items():
                if f"Subject: {subject}\r\n".encode() in message.raw:
                    return name, uid
        raise KeyError(subject)


class FakeImap:
    def __init__(self, server: FakeImapServer, login: str, password: str):
        if password != server.password or login not in login_names(server.email):
            raise ReauthRequired("AUTHENTICATIONFAILED")
        self.server = server
        self.selected: str | None = None

    def _state(self) -> FakeMailboxState:
        if self.selected is None or self.selected not in self.server.mailboxes:
            raise ImapError("no mailbox selected")
        return self.server.mailboxes[self.selected]

    def list_mailboxes(self) -> list[tuple[tuple[str, ...], str, str]]:
        names = set(self.server.mailboxes)
        result = []
        for name, state in self.server.mailboxes.items():
            flags = [state.special] if state.special else []
            flags.append("\\HasChildren" if any(n.startswith(name + "/") for n in names) else "\\HasNoChildren")
            result.append((tuple(flags), self.server.delimiter, name))
        return result

    def select(self, mailbox: str, readonly: bool) -> tuple[int, int]:
        if mailbox not in self.server.mailboxes:
            raise ImapError(f"no mailbox {mailbox}")
        self.selected = mailbox
        state = self.server.mailboxes[mailbox]
        return state.uidvalidity, state.uidnext

    def search(self, criteria: list[Any]) -> list[int]:
        state = self._state()
        uids = sorted(state.messages)
        if criteria and criteria[0] == "FLAGGED":
            uids = [uid for uid in uids if "\\Flagged" in state.messages[uid].flags]
        elif criteria and criteria[0] == "UID":
            low = int(str(criteria[1]).split(":")[0])
            uids = [uid for uid in uids if uid >= low] or uids[-1:]
        elif criteria and criteria[0] == "HEADER":
            wanted = str(criteria[2]).encode()
            uids = [uid for uid in uids if wanted in state.messages[uid].raw]
        return uids

    def fetch_meta(self, uids: list[int]) -> dict[int, Meta]:
        state = self._state()
        result = {}
        for uid in uids:
            message = state.messages.get(uid)
            if message is None:
                continue
            header, _, body = message.raw.partition(b"\r\n\r\n")
            result[uid] = Meta(tuple(message.flags), message.internaldate, header + b"\r\n\r\n", body[:PREVIEW_BYTES], False)
        return result

    def fetch_flags(self, uids: list[int]) -> dict[int, tuple[str, ...]]:
        state = self._state()
        return {uid: tuple(state.messages[uid].flags) for uid in uids if uid in state.messages}

    def fetch_raw(self, uid: int) -> bytes | None:
        message = self._state().messages.get(uid)
        return message.raw if message else None

    def set_flags(self, uids: list[int], flags: list[str], add: bool) -> None:
        state = self._state()
        for uid in uids:
            if uid in state.messages:
                if add:
                    state.messages[uid].flags |= set(flags)
                else:
                    state.messages[uid].flags -= set(flags)

    def move(self, uids: list[int], destination: str) -> tuple[int, dict[int, int]]:
        if destination not in self.server.mailboxes:
            raise ImapError(f"no mailbox {destination}")
        mapping = {
            uid: self.server.move_out(self.selected or "", uid, destination)
            for uid in uids if uid in self._state().messages
        }
        return self.server.mailboxes[destination].uidvalidity, mapping

    def create(self, name: str) -> None:
        if name in self.server.mailboxes:
            raise FolderExists(name)
        self.server.mailboxes[name] = FakeMailboxState(next(self.server._validity))  # noqa: SLF001

    def rename(self, old: str, new: str) -> None:
        if new in self.server.mailboxes:
            raise FolderExists(new)
        for name in list(self.server.mailboxes):
            if name == old or name.startswith(old + "/"):
                self.server.mailboxes[new + name[len(old):]] = self.server.mailboxes.pop(name)

    def delete(self, name: str) -> None:
        self.server.mailboxes.pop(name, None)

    def status(self, name: str) -> tuple[int, int]:
        state = self.server.mailboxes[name]
        return len(state.messages), sum(1 for m in state.messages.values() if "\\Seen" not in m.flags)

    def append(self, mailbox: str, raw: bytes, seen: bool) -> None:
        self.server.add(mailbox, raw, {"\\Seen"} if seen else set())

    def noop(self) -> None:
        pass

    def logout(self) -> None:
        pass


# MARK: - Pool


class _Pooled:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.connection: ImapConnection | None = None
        self.used = 0.0


class Pool:
    """One open IMAP session per account, used by one call at a time. A session idle for a while is
    checked with NOOP before reuse; a broken one is reopened once."""

    def __init__(self) -> None:
        self._entries: dict[str, _Pooled] = {}
        self._guard = threading.Lock()

    def run(self, key: str, opener: Callable[[], ImapConnection], work: Callable[[ImapConnection], T]) -> T:
        with self._guard:
            entry = self._entries.setdefault(key, _Pooled())
        with entry.lock:
            for attempt in range(2):
                try:
                    if entry.connection is None:
                        entry.connection = opener()
                    elif time.monotonic() - entry.used > 60:
                        entry.connection.noop()
                    result = work(entry.connection)
                    entry.used = time.monotonic()
                    return result
                except (ReauthRequired, ProviderError):
                    raise
                except (OSError, EOFError) as error:
                    self._drop(entry)
                    if attempt == 1:
                        raise ImapError(f"iCloud connection failed: {error}") from error
                except Exception as error:
                    # imapclient raises its own errors for refused commands; a dead socket shows up here too.
                    self._drop(entry)
                    if attempt == 1 or "socket" not in str(error).lower():
                        raise ImapError(str(error)) from error
            raise ImapError("unreachable")

    def forget(self, key: str) -> None:
        with self._guard:
            entry = self._entries.pop(key, None)
        if entry is not None:
            with entry.lock:
                self._drop(entry)

    @staticmethod
    def _drop(entry: _Pooled) -> None:
        if entry.connection is not None:
            entry.connection.logout()
        entry.connection = None


pool = Pool()


def parse_message(raw: bytes) -> Any:
    return BytesParser(policy=compat32).parsebytes(raw)
