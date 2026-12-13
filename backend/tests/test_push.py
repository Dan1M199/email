import base64
import json
import uuid
from datetime import timedelta
from pathlib import Path
from types import SimpleNamespace

import httpx
import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from sqlalchemy import select

from app.config import get_settings
from app.db import sessionmaker
from app.models import Message, PushDevice, utcnow
from app.push import APNs, Preferences, policy
from app.push_worker import process
from tests.test_flow import connect

KEY = bytes(range(32))


def unseal(data):
    pm = data["pm"]
    raw = base64.b64decode(pm["enc"])
    aad = f"{pm['message_id']}:{pm['account_id']}:{data['aps']['category']}".encode()
    return json.loads(AESGCM(KEY).decrypt(raw[:12], raw[12:], aad))


async def test_samples():
    samples = list((Path(__file__).parents[2] / "Tests/Push").glob("*.apns"))
    assert len(samples) == 6
    for path in samples:
        sample = json.loads(path.read_text())
        assert sample["aps"]["category"] == path.stem
        assert unseal(sample)["email"]


async def test_policy():
    m = SimpleNamespace(account_id="one", from_email="a@example.test", classification=None)
    prefs = Preferences()
    assert policy(m, prefs) is None
    m.classification = dict(category="people", needs_action="reply", priority="normal")
    assert policy(m, prefs) is None
    prefs.vips = ["A@example.test"]
    assert policy(m, prefs) == ("NEEDS_REPLY", "time-sensitive", 0.4)
    m.classification.update(category="newsletters", needs_action="none")
    assert policy(m, prefs) is None
    prefs.level = "all"
    assert policy(m, prefs)[0] == "NEWSLETTER"
    m.classification.update(category="shipping")
    assert policy(m, prefs)[1] == "passive"
    prefs.disabled_accounts = ["one"]
    assert policy(m, prefs) is None


async def test_delivery_and_cleanup(signed_in):
    account = await connect(signed_in)
    device = uuid.uuid4()
    reg = dict(id=str(device), token="ab" * 32, key=base64.b64encode(KEY).decode(),
               environment="development", preferences={})
    result = await signed_in.post("/devices", json=reg)
    assert result.status_code == 200, result.text
    reg.pop("key")
    assert (await signed_in.post("/devices", json=reg)).status_code == 200
    assert (await signed_in.patch(f"/devices/{device}", json={"level": "all", "badge": "unread"})).status_code == 200
    settings = get_settings().model_copy(update={"anthropic_api_key": ""})
    sent = []

    class Transport:
        async def send(self, d, data, collapse, background=False):
            sent.append(data)
            return True

    async def deliver():
        await process(device, settings, Transport())

    async with sessionmaker()() as session:
        d = await session.get(PushDevice, device)
        assert d.secret != KEY
        m = await session.scalar(select(Message).where(Message.subject == "Pipeline review moved"))
        m.received_at = utcnow() + timedelta(seconds=1)
        await session.commit()
        mid = m.id
    await deliver()
    assert not sent
    async with sessionmaker()() as session:
        m = await session.get(Message, mid)
        m.classification = dict(priority="urgent", category="needs_reply", needs_action="reply", summary="Private")
        await session.commit()
    await deliver()
    await deliver()
    assert len(sent) == 1 and "Private" not in str(sent[0])
    assert sent[0]["aps"]["thread-id"] == account
    assert unseal(sent[0])["summary"] == "Private"
    result = await signed_in.post(f"/v1/messages/{mid}/reply", json={"text": "Yes", "signature": "Dan"})
    assert result.status_code == 200, result.text
    await signed_in.post("/v1/messages/actions", json={"ids": [str(mid)], "op": "read"})
    await deliver()
    assert sent[1]["pm"]["remove"] == [str(mid)]
    assert sent[1]["aps"] == {"content-available": 1}
    assert (await signed_in.delete(f"/devices/{device}")).status_code == 204


async def test_apns_headers(tmp_path):
    key = ec.generate_private_key(ec.SECP256R1())
    file = tmp_path / "test.p8"
    file.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                       serialization.NoEncryption()))
    settings = get_settings().model_copy(update=dict(apns_key_file=str(file), apns_team_id="test", apns_key_id="abc"))

    async def check(request):
        assert request.url.host == "api.sandbox.push.apple.com"
        assert request.headers["apns-topic"] == settings.apple_bundle_id
        assert request.headers["apns-push-type"] == "alert"
        assert jwt.decode(request.headers["authorization"][7:], key.public_key(), algorithms=["ES256"])["iss"] == "test"
        return httpx.Response(200)

    async with httpx.AsyncClient(transport=httpx.MockTransport(check), http2=True) as client:
        sender = APNs(settings, client)
        assert await sender.send(SimpleNamespace(environment="development", token="abc"), {}, "msg")

