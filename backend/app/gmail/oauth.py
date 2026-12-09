"""Google OAuth for Gmail. The web flow runs through this backend, so the client secret and the refresh
token never reach the phone (SPEC A2). PKCE is used as well."""

import base64
import hashlib
import secrets
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode

import httpx

from ..config import Settings

AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
REVOKE_URL = "https://oauth2.googleapis.com/revoke"
# Read, label, archive, trash and send. (Full mailbox delete isn't needed: Delete = move to Trash.)
SCOPES = ["https://www.googleapis.com/auth/gmail.modify"]


class ReauthRequired(Exception):
    """The refresh token was revoked or expired; the account shows "needs you to sign in again"."""


@dataclass
class TokenSet:
    access_token: str
    expires_at: datetime
    refresh_token: str | None
    scope: str


def new_pkce() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(64)[:96]
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    return verifier, challenge


def authorization_url(settings: Settings, state: str, code_challenge: str, login_hint: str | None = None) -> str:
    params = {
        "client_id": settings.google_client_id,
        "redirect_uri": settings.google_redirect_uri,
        "response_type": "code",
        "scope": " ".join(SCOPES),
        "access_type": "offline",
        # Always ask, so Google always returns a refresh token (reconnects included).
        "prompt": "consent",
        "include_granted_scopes": "true",
        "state": state,
        "code_challenge": code_challenge,
        "code_challenge_method": "S256",
    }
    if login_hint:
        params["login_hint"] = login_hint
    return f"{AUTH_URL}?{urlencode(params)}"


def _token_set(payload: dict) -> TokenSet:
    return TokenSet(
        access_token=payload["access_token"],
        expires_at=datetime.now(timezone.utc) + timedelta(seconds=int(payload.get("expires_in", 3600)) - 60),
        refresh_token=payload.get("refresh_token"),
        scope=payload.get("scope", ""),
    )


async def exchange_code(http: httpx.AsyncClient, settings: Settings, code: str, code_verifier: str) -> TokenSet:
    response = await http.post(
        TOKEN_URL,
        data={
            "code": code,
            "client_id": settings.google_client_id,
            "client_secret": settings.google_client_secret,
            "redirect_uri": settings.google_redirect_uri,
            "grant_type": "authorization_code",
            "code_verifier": code_verifier,
        },
    )
    response.raise_for_status()
    return _token_set(response.json())


async def refresh(http: httpx.AsyncClient, settings: Settings, refresh_token: str) -> TokenSet:
    response = await http.post(
        TOKEN_URL,
        data={
            "client_id": settings.google_client_id,
            "client_secret": settings.google_client_secret,
            "refresh_token": refresh_token,
            "grant_type": "refresh_token",
        },
    )
    if response.status_code in (400, 401):
        # invalid_grant: revoked, password changed, or (consent screen in Testing) 7-day expiry.
        raise ReauthRequired(response.text)
    response.raise_for_status()
    return _token_set(response.json())


async def revoke(http: httpx.AsyncClient, token: str) -> None:
    await http.post(REVOKE_URL, data={"token": token})
