"""Per-installation notification policy and APNs wire format."""
import base64
import json
import os
import re
import time
from datetime import timedelta
from enum import StrEnum
from pathlib import Path
from typing import Literal

import httpx
import jwt
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from pydantic import BaseModel, Field

from . import crypto
from .models import utcnow


class Preferences(BaseModel):
    level: Literal["priority", "all", "off"] = "priority"
    disabled_accounts: list[str] = Field(default_factory=list, max_length=200)
    vip_enabled: bool = True
    vips: list[str] = Field(default_factory=list, max_length=1000)
    time_sensitive: bool = True
    badge: Literal["needs", "unread", "off"] = "needs"


class NotificationSound(StrEnum):
    regular = "regular"
    priority = "priority"


def category(c):
    kind = c["category"]
    if kind in ("newsletters", "promos"):
        return "NEWSLETTER"
    if kind in ("bills", "deadlines") or c.get("needs_action") in ("pay", "sign"):
        return "BILL"
    if kind in ("receipts", "shipping"):
        return "RECEIPT"
    if kind == "needs_reply" or c.get("needs_action") == "reply":
        return "NEEDS_REPLY"
    return "PEOPLE" if kind == "people" else "DEFAULT"


def policy(m, prefs):
    c = m.classification
    if not c or not c.get("category") or not c.get("priority") or not c.get("needs_action"):
        return None
    if prefs.level == "off" or str(m.account_id) in prefs.disabled_accounts:
        return None
    vip = prefs.vip_enabled and m.from_email.casefold() in {v.casefold() for v in prefs.vips}
    kind = category(c)
    priority = c["priority"]
    if prefs.level != "all" and (kind == "NEWSLETTER" or not (vip or priority in ("urgent", "high"))):
        return None
    level = "passive" if kind == "RECEIPT" else "active"
    if prefs.time_sensitive and (priority == "urgent" or (vip and c["needs_action"] != "none")):
        level = "time-sensitive"
    return kind, level, {"urgent": 1.0, "high": 0.7, "normal": 0.4, "low": 0.1}.get(priority, 0.4)


def compact(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()


def seal(data, key, message_id, account_id, kind):
    nonce = os.urandom(12)
    aad = f"{message_id}:{account_id}:{kind}".encode()
    return base64.b64encode(nonce + AESGCM(key).encrypt(nonce, compact(data), aad)).decode()


def payload(m, account, device, badge, settings):
    decision = policy(m, Preferences(**device.preferences))
    if not decision:
        return None
    kind, level, score = decision
    c = m.classification
    priority = score >= 0.7 or kind == "NEEDS_REPLY"
    sound = NotificationSound.priority if priority else NotificationSound.regular
    filename = getattr(settings, f"apns_{sound.value}_sound", "default")
    aps = {"alert": {"title": "Paper Mail", "body": "New email"}, "mutable-content": 1,
           "thread-id": str(account.id), "category": kind, "interruption-level": level,
           "relevance-score": score, "badge": badge,
           "sound": filename if re.fullmatch(r"[\w-]+\.caf", filename) else "default"}
    pm = {"message_id": str(m.id), "account_id": str(account.id)}
    replies = c.get("suggested_replies") or [c.get("draft_reply")]
    remind = c.get("remind_at") or c.get("snooze_until")
    if kind == "BILL" and not remind:
        remind = (utcnow() + timedelta(days=1)).isoformat()
    data = dict(sender=(m.from_name or m.from_email)[:100], email=m.from_email, recipient=account.email,
                account=account.nickname or {"gmail": "Gmail", "outlook": "Outlook", "icloud": "iCloud"}[account.provider],
                subject=m.subject[:200], summary=(c.get("summary") or "")[:120],
                preview=(crypto.decrypt(m.body_text) or m.snippet)[:600], priority=priority,
                replies=[r[:100] for r in replies if r][:2], remind_at=remind,
                reason=(c.get("drop_reason") or "")[:160], others=max(0, len(m.to) + len(m.cc) - 1),
                unsubscribe_available=bool(m.list_unsubscribe), avatar_url=c.get("avatar_url"))
    key = base64.b64decode(crypto.decrypt(device.secret))
    result = {"aps": aps, "pm": pm}
    # APNs limits bytes, not characters. Preserve valid Unicode and complete replies.
    for field in ("avatar_url", "preview", "reason", "replies", "subject", "summary", "sender"):
        pm["enc"] = seal(data, key, m.id, account.id, kind)
        if len(compact(result)) <= 4096:
            return result
        if field == "avatar_url":
            data[field] = None
        elif field == "replies":
            data[field] = []
        else:
            while data[field] and len(compact(result)) > 4096:
                data[field] = data[field][:-32]
                pm["enc"] = seal(data, key, m.id, account.id, kind)
    return result if len(compact(result)) <= 4096 else None


class APNs:
    def __init__(self, settings, client: httpx.AsyncClient):
        self.settings = settings
        self.client = client
        self.key = Path(settings.apns_key_file).read_bytes()
        self.expires = 0

    async def send(self, device, body, collapse_id, background=False):
        now = int(time.time())
        if now >= self.expires:
            self.token = jwt.encode({"iss": self.settings.apns_team_id, "iat": now}, self.key,
                                    algorithm="ES256", headers={"kid": self.settings.apns_key_id})
            self.expires = now + 3000
        host = "api.sandbox.push.apple.com" if device.environment == "development" else "api.push.apple.com"
        response = await self.client.post(f"https://{host}/3/device/{device.token}", content=compact(body), headers={
            "authorization": f"bearer {self.token}", "apns-topic": self.settings.apple_bundle_id,
            "apns-push-type": "background" if background else "alert",
            "apns-priority": "5" if background else "10", "apns-collapse-id": str(collapse_id),
            "apns-expiration": str(now + 3600), "content-type": "application/json"})
        if response.status_code == 410:
            return False
        if response.status_code != 200:
            # Never put the token-bearing URL or message content into logs.
            raise RuntimeError(f"APNs status {response.status_code}")
        return True
