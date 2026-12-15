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
    apns_key_file: str = ""
    apns_key_id: str = ""
    apns_team_id: str = ""
    apns_regular_sound: str = "default"
    apns_priority_sound: str = "default"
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

    # Microsoft Entra app registration (personal accounts) for Outlook.com through Microsoft Graph.
    microsoft_client_id: str = ""
    microsoft_client_secret: str = ""
    # "consumers" keeps sign-in to personal Microsoft accounts (SPEC A1: no work accounts).
    microsoft_tenant: str = "consumers"
    # "graph" or "fake" (APP_ENV=dev only), like GMAIL_CLIENT.
    outlook_client: str = "graph"
    outlook_poll_seconds: int = 20

    # iCloud Mail over IMAP and SMTP, signed in with an app-specific password.
    icloud_imap_host: str = "imap.mail.me.com"
    icloud_imap_port: int = 993
    icloud_smtp_host: str = "smtp.mail.me.com"
    icloud_smtp_port: int = 587
    # "imap" or "fake" (APP_ENV=dev only).
    icloud_client: str = "imap"
    # The worker keeps an IMAP IDLE connection per iCloud account; this poll is the safety net.
    icloud_poll_seconds: int = 120

    # Outlook and iCloud have no snooze; snoozed mail waits in this folder until it's due.
    snooze_folder: str = "Snoozed"
    # How much of an Outlook or iCloud inbox the first sync pulls.
    initial_sync_limit: int = 500

    # Anthropic API (SPEC A3). The key lives only here. Empty: AI features answer "AI isn't set up yet".
    anthropic_api_key: str = ""
    # Model IDs (A3: AI_MODEL_FAST, AI_MODEL_SMART), swappable without an app release.
    ai_model_fast: str = "claude-haiku-5-5"
    ai_model_smart: str = "claude-sonnet-5-5"
    # "anthropic" or "fake" (APP_ENV=dev only): canned drafts for UI work before the key exists.
    ai_client: str = "anthropic"
    ai_monthly_cents: int = Field(default=500, ge=0, le=500)
    ai_push_enabled: bool = False
    ask_ai_enabled: bool = True
    ask_monthly_tokens: int = Field(default=1_000_000, ge=0)

    @property
    def is_dev(self) -> bool:
        return self.app_env == "dev"

    @property
    def google_redirect_uri(self) -> str:
        return f"{self.public_base_url.rstrip('/')}/oauth/google/callback"

    @property
    def microsoft_redirect_uri(self) -> str:
        return f"{self.public_base_url.rstrip('/')}/oauth/microsoft/callback"

    def fake(self, provider: str) -> bool:
        """The in-memory mailbox for this provider (tests, and the app before real sign-in exists)."""
        choice = {"gmail": self.gmail_client, "outlook": self.outlook_client, "icloud": self.icloud_client}[provider]
        if choice != "fake":
            return False
        if not self.is_dev:
            raise RuntimeError(f"{provider.upper()}_CLIENT=fake is only allowed with APP_ENV=dev")
        return True


@lru_cache
def get_settings() -> Settings:
    return Settings()  # type: ignore[call-arg]
