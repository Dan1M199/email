import asyncio
import base64
import ipaddress
import re
import socket
import uuid
from urllib.parse import urlsplit

import httpx
from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, select
from typing import Literal

from .. import crypto
from ..models import Account, Message, PushDevice
from ..push import Preferences
from ..security import AppSettings, CurrentUser, DBSession
from .messages import _message, action, body, send
from ..schemas import ActionIn, SendIn

router = APIRouter(tags=["notifications"])


class Registration(BaseModel):
    id: uuid.UUID
    token: str = Field(pattern=r"^[a-f0-9]{32,256}$")
    environment: Literal["development", "production"]
    key: str | None = None
    preferences: Preferences


async def badge(session, device):
    q = select(func.count()).select_from(Message).join(Account).where(
        Account.user_id == device.user_id, Message.in_inbox, ~Message.is_read, ~Message.is_trashed, ~Message.gone)
    prefs = Preferences(**device.preferences)
    if prefs.badge == "off" or prefs.level == "off":
        return 0
    if prefs.badge == "needs":
        q = q.where(Message.classification["needs_action"].as_string().in_(["pay", "reply", "sign"]))
    return await session.scalar(q)


async def owned(session, user, device_id):
    device = await session.get(PushDevice, device_id)
    if device is None or device.user_id != user.id:
        raise HTTPException(404, "Unknown installation")
    return device


@router.post("/devices")
async def register(reg: Registration, user: CurrentUser, session: DBSession):
    device = await session.get(PushDevice, reg.id)
    if device and device.user_id != user.id:
        raise HTTPException(409, "Different installation")
    if not device and not reg.key:
        raise HTTPException(404, "Key required")
    if reg.key:
        try:
            if len(base64.b64decode(reg.key, validate=True)) != 32:
                raise ValueError()
        except ValueError:
            raise HTTPException(422, "Invalid device key")
    if not device:
        device = PushDevice(id=reg.id, user_id=user.id)
        await session.execute(delete(PushDevice).where(PushDevice.token == reg.token))
        session.add(device)
    if reg.key:
        device.secret = crypto.encrypt(reg.key)
    device.environment = reg.environment
    device.token = reg.token
    device.preferences = reg.preferences.model_dump()
    await session.commit()
    return {"id": device.id, "badge": await badge(session, device)}


@router.patch("/devices/{device_id}")
async def update(device_id: uuid.UUID, prefs: Preferences, user: CurrentUser, session: DBSession):
    device = await owned(session, user, device_id)
    device.preferences = prefs.model_dump()
    await session.commit()
    return {"id": device.id, "badge": await badge(session, device)}


@router.delete("/devices/{device_id}", status_code=204)
async def unregister(device_id: uuid.UUID, user: CurrentUser, session: DBSession):
    await session.delete(await owned(session, user, device_id))
    await session.commit()


class Reply(BaseModel):
    text: str = Field(min_length=1, max_length=20000)
    signature: str = ""


@router.post("/v1/messages/{message_id}/reply")
async def reply(message_id: uuid.UUID, content: Reply, user: CurrentUser, session: DBSession, settings: AppSettings):
    message, account = await _message(session, user, message_id)
    original = await body(message_id, user, session, settings)
    quote = "\n".join("> " + line for line in (original.text or message.snippet).splitlines())
    text = content.text + (f"\n\n{content.signature}" if content.signature else "")
    text += f"\n\nOn {message.received_at:%b %d, %Y}, {message.from_email} wrote:\n{quote}"
    subject = message.subject if message.subject.lower().startswith("re:") else "Re: " + message.subject
    outgoing = SendIn(account_id=account.id, to=[message.from_email], subject=subject, body=text, reply_to_id=message.id)
    return await send(outgoing, user, session, settings)


@router.post("/v1/messages/{message_id}/unsubscribe")
async def unsubscribe(message_id: uuid.UUID, user: CurrentUser, session: DBSession, settings: AppSettings):
    message, _ = await _message(session, user, message_id)
    match = re.search(r"<(https://[^<>\s]+)>", message.list_unsubscribe or "")
    if not match or (message.list_unsubscribe_post or "").strip().lower() != "list-unsubscribe=one-click":
        raise HTTPException(409, "One-click unsubscribe unavailable")
    # Email headers are untrusted. Pin a public address, retain TLS verification and never redirect.
    try:
        url = urlsplit(match[1])
        if not url.hostname or url.username or url.port not in (443, None):
            raise ValueError()
        answers = await asyncio.get_running_loop().getaddrinfo(url.hostname, 443, type=socket.SOCK_STREAM)
        ip = ipaddress.ip_address(answers[0][4][0])
        if not ip.is_global or ip.is_multicast:
            raise ValueError()
        async with httpx.AsyncClient(trust_env=False, timeout=5) as client:
            async with client.stream("POST", httpx.URL(match[1]).copy_with(host=str(ip)),
                                     headers={"Host": url.hostname}, extensions={"sni_hostname": url.hostname},
                                     data={"List-Unsubscribe": "One-Click"}) as response:
                response.raise_for_status()
    except (ValueError, OSError, httpx.HTTPError) as exc:
        raise HTTPException(502, "Unsubscribe unavailable") from exc
    return await action(ActionIn(op="read", ids=[message_id]), user, session, settings)
