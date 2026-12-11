"""Microsoft sign-in for Outlook.com (Microsoft identity platform v2, personal accounts). The web flow
runs through this backend with PKCE, so the client secret and the refresh token never reach the phone
(SPEC A2)."""

from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode

import httpx

from ..common import ReauthRequired
from ..config import Settings
from ..gmail.oauth import TokenSet

# Read, move, flag and send mail; read the signed-in address; keep access (refresh token).
SCOPES = [
    "offline_access",
    "https://graph.microsoft.com/Mail.ReadWrite",
    "https://graph.microsoft.com/Mail.Send",
    "https://graph.microsoft.com/User.Read",
]


def _authority(settings: Settings) -> str:
    return f"https://login.microsoftonline.com/{settings.microsoft_tenant}/oauth2/v2.0"


def authorization_url(settings: Settings, state: str, code_challenge: str, login_hint: str | None = None) -> str:
    params = {
        "client_id": settings.microsoft_client_id,
        "redirect_uri": settings.microsoft_redirect_uri,
        "response_type": "code",
        "response_mode": "query",
        "scope": " ".join(SCOPES),
        "state": state,
        "code_challenge": code_challenge,
        "code_challenge_method": "S256",
        # Lets Dan pick which Microsoft account (two Outlooks coexist).
        "prompt": "select_account",
    }
    if login_hint:
        params["login_hint"] = login_hint
    return f"{_authority(settings)}/authorize?{urlencode(params)}"


def _token_set(payload: dict) -> TokenSet:
    return TokenSet(
        access_token=payload["access_token"],
        expires_at=datetime.now(timezone.utc) + timedelta(seconds=int(payload.get("expires_in", 3600)) - 60),
        refresh_token=payload.get("refresh_token"),
        scope=payload.get("scope", ""),
    )


async def exchange_code(http: httpx.AsyncClient, settings: Settings, code: str, code_verifier: str) -> TokenSet:
    response = await http.post(
        f"{_authority(settings)}/token",
        data={
            "client_id": settings.microsoft_client_id,
            "client_secret": settings.microsoft_client_secret,
            "code": code,
            "redirect_uri": settings.microsoft_redirect_uri,
            "grant_type": "authorization_code",
            "code_verifier": code_verifier,
            "scope": " ".join(SCOPES),
        },
    )
    response.raise_for_status()
    return _token_set(response.json())


async def refresh(http: httpx.AsyncClient, settings: Settings, refresh_token: str) -> TokenSet:
    """Microsoft hands back a new refresh token each time; the vault keeps the newest."""
    response = await http.post(
        f"{_authority(settings)}/token",
        data={
            "client_id": settings.microsoft_client_id,
            "client_secret": settings.microsoft_client_secret,
            "refresh_token": refresh_token,
            "grant_type": "refresh_token",
            "scope": " ".join(SCOPES),
        },
    )
    if response.status_code in (400, 401):
        # invalid_grant: consent removed, password changed, or 90 days unused.
        raise ReauthRequired(response.text)
    response.raise_for_status()
    return _token_set(response.json())
