"""Settings, read from the environment (and `.env` in development).

Secrets (JWT secret, token vault key, Google client secret, later the Anthropic key) live only here,
never in the app (SPEC A2, A3).
"""

from functools import lru_cache

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    # dev | prod. Dev unlocks the developer sign-in and the fake Gmail client.
    app_env: str = "dev"
    # Public base URL of this backend as the phone's browser sees it (OAuth redirect target).
    public_base_url: str = "http://localhost:8000"

    database_url: str = "postgresql+asyncpg://localhost/mail"

    # App session tokens (HS256).
    jwt_secret: str = Field(min_length=32)
    jwt_ttl_days: int = 30

    # Fernet key (urlsafe base64, 32 bytes) for the token vault and message bodies at rest.
    token_vault_key: str

    # Sign in with Apple: the app's bundle ID is the token audience.
    apple_bundle_id: str = "com.emaildan.dan"
    # Optional comma-separated allowlist of Apple user IDs. Empty: the first user owns the server.
    allowed_apple_subs: str = ""

    # Developer sign-in (APP_ENV=dev only). Empty disables it.
    dev_login_code: str = ""

    # Custom URL scheme the OAuth callback hands back to (ASWebAuthenticationSession).
    app_callback_scheme: str = "emaildan"

    # Google OAuth web client (Google Cloud console → Credentials).
    google_client_id: str = ""
    google_client_secret: str = ""

    # Gmail push: Pub/Sub topic Gmail publishes to, and the pull subscription the worker reads.
    # Both empty: the worker polls instead.
    gmail_pubsub_topic: str = ""
    gmail_pubsub_subscription: str = ""
    # Seconds between polls when Pub/Sub isn't set up, and the safety-net poll when it is.
    gmail_poll_seconds: int = 20
    gmail_fallback_poll_seconds: int = 300

    # How much of the inbox the first sync pulls.
    gmail_initial_sync_limit: int = 500
    # Gmail has no snooze API; snoozed mail leaves the inbox under this label until it's due.
    gmail_snooze_label: str = "Mail app/Snoozed"
    # "fake" swaps in an in-memory mailbox for tests and local UI work (APP_ENV=dev only).
    gmail_client: str = "google"

    @property
    def is_dev(self) -> bool:
        return self.app_env == "dev"

    @property
    def google_redirect_uri(self) -> str:
        return f"{self.public_base_url.rstrip('/')}/oauth/google/callback"


@lru_cache
def get_settings() -> Settings:
    return Settings()  # type: ignore[call-arg]
