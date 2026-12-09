"""Environment-driven settings for the Multi Drive FastAPI backend."""

from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

_BACKEND_ROOT = Path(__file__).resolve().parent.parent
load_dotenv(_BACKEND_ROOT / ".env")


@dataclass(frozen=True)
class GoogleOAuthSettings:
    """Server-side Google OAuth client configuration (never exposed to clients)."""

    client_id: str
    client_secret: str
    client_type: str = "installed"  # "installed" (Desktop) or "web"
    authorization_endpoint: str = "https://accounts.google.com/o/oauth2/v2/auth"
    token_endpoint: str = "https://oauth2.googleapis.com/token"
    revocation_endpoint: str = "https://oauth2.googleapis.com/revoke"
    userinfo_endpoint: str = "https://openidconnect.googleapis.com/v1/userinfo"
    drive_about_endpoint: str = "https://www.googleapis.com/drive/v3/about"
    public_callback_uri: str | None = None

    def __repr__(self) -> str:
        return (
            f"GoogleOAuthSettings(client_type={self.client_type!r}, "
            f"client_id_configured={bool(self.client_id)}, "
            f"client_secret_configured={bool(self.client_secret)}, "
            f"public_callback_uri={self.public_callback_uri!r})"
        )


def _looks_like_placeholder(value: str) -> bool:
    upper = value.strip().upper()
    return (
        not upper
        or upper.startswith("YOUR_")
        or upper.startswith("REPLACE_")
        or "CHANGE_ME" in upper
        or (value.startswith("<") and value.endswith(">"))
    )


def load_google_oauth_settings_from_env() -> GoogleOAuthSettings | None:
    """Loads Google OAuth client credentials from env vars or protected JSON file."""
    public_callback = os.getenv("GOOGLE_OAUTH_PUBLIC_CALLBACK_URI", "").strip() or None

    env_client_id = os.getenv("GOOGLE_OAUTH_CLIENT_ID", "").strip()
    env_client_secret = os.getenv("GOOGLE_OAUTH_CLIENT_SECRET", "").strip()
    if env_client_id and env_client_secret:
        if _looks_like_placeholder(env_client_id) or _looks_like_placeholder(env_client_secret):
            return None
        return GoogleOAuthSettings(
            client_id=env_client_id,
            client_secret=env_client_secret,
            client_type=os.getenv("GOOGLE_OAUTH_CLIENT_TYPE", "installed").strip() or "installed",
            public_callback_uri=public_callback,
        )

    client_file_raw = os.getenv("GOOGLE_OAUTH_CLIENT_FILE", "").strip()
    if not client_file_raw:
        return None

    client_file = Path(client_file_raw)
    if not client_file.is_file():
        return None

    try:
        payload = json.loads(client_file.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None

    if not isinstance(payload, dict):
        return None

    client_type = "installed"
    section: dict = payload
    if isinstance(payload.get("installed"), dict):
        section = payload["installed"]
        client_type = "installed"
    elif isinstance(payload.get("web"), dict):
        section = payload["web"]
        client_type = "web"

    client_id = str(section.get("client_id", "")).strip()
    client_secret = str(section.get("client_secret", "")).strip()
    if _looks_like_placeholder(client_id) or _looks_like_placeholder(client_secret):
        return None

    return GoogleOAuthSettings(
        client_id=client_id,
        client_secret=client_secret,
        client_type=client_type,
        authorization_endpoint=str(
            section.get("auth_uri") or "https://accounts.google.com/o/oauth2/v2/auth"
        ).strip(),
        token_endpoint=str(
            section.get("token_uri") or "https://oauth2.googleapis.com/token"
        ).strip(),
        public_callback_uri=public_callback,
    )


@dataclass(frozen=True)
class OneDriveOAuthSettings:
    """Server-side Microsoft OneDrive OAuth client configuration (never exposed to clients)."""

    client_id: str
    client_secret: str
    tenant: str = "common"
    authorization_endpoint: str = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
    token_endpoint: str = "https://login.microsoftonline.com/common/oauth2/v2.0/token"
    userinfo_endpoint: str = "https://graph.microsoft.com/v1.0/me"
    drive_endpoint: str = "https://graph.microsoft.com/v1.0/me/drive"
    public_callback_uri: str | None = None

    def __repr__(self) -> str:
        return (
            f"OneDriveOAuthSettings(tenant={self.tenant!r}, "
            f"client_id_configured={bool(self.client_id)}, "
            f"client_secret_configured={bool(self.client_secret)}, "
            f"public_callback_uri={self.public_callback_uri!r})"
        )


@dataclass(frozen=True)
class DropboxOAuthSettings:
    """Server-side Dropbox OAuth client configuration (never exposed to clients)."""

    client_id: str
    client_secret: str
    authorization_endpoint: str = "https://www.dropbox.com/oauth2/authorize"
    token_endpoint: str = "https://api.dropboxapi.com/oauth2/token"
    revocation_endpoint: str = "https://api.dropboxapi.com/2/auth/token/revoke"
    account_endpoint: str = "https://api.dropboxapi.com/2/users/get_current_account"
    space_usage_endpoint: str = "https://api.dropboxapi.com/2/users/get_space_usage"
    public_callback_uri: str | None = None

    def __repr__(self) -> str:
        return (
            f"DropboxOAuthSettings(client_id_configured={bool(self.client_id)}, "
            f"client_secret_configured={bool(self.client_secret)}, "
            f"public_callback_uri={self.public_callback_uri!r})"
        )


def load_onedrive_oauth_settings_from_env() -> OneDriveOAuthSettings | None:
    """Loads Microsoft OneDrive OAuth client credentials from environment variables."""
    client_id = os.getenv("ONEDRIVE_OAUTH_CLIENT_ID", "").strip()
    client_secret = os.getenv("ONEDRIVE_OAUTH_CLIENT_SECRET", "").strip()
    if not client_id or not client_secret:
        return None
    if _looks_like_placeholder(client_id) or _looks_like_placeholder(client_secret):
        return None
    tenant = os.getenv("ONEDRIVE_OAUTH_TENANT", "common").strip() or "common"
    public_callback = os.getenv("ONEDRIVE_OAUTH_PUBLIC_CALLBACK_URI", "").strip() or None
    return OneDriveOAuthSettings(
        client_id=client_id,
        client_secret=client_secret,
        tenant=tenant,
        authorization_endpoint=f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize",
        token_endpoint=f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token",
        public_callback_uri=public_callback,
    )


def load_dropbox_oauth_settings_from_env() -> DropboxOAuthSettings | None:
    """Loads Dropbox OAuth client credentials from environment variables."""
    client_id = os.getenv("DROPBOX_OAUTH_CLIENT_ID", "").strip()
    client_secret = os.getenv("DROPBOX_OAUTH_CLIENT_SECRET", "").strip()
    if not client_id or not client_secret:
        return None
    if _looks_like_placeholder(client_id) or _looks_like_placeholder(client_secret):
        return None
    public_callback = os.getenv("DROPBOX_OAUTH_PUBLIC_CALLBACK_URI", "").strip() or None
    return DropboxOAuthSettings(
        client_id=client_id,
        client_secret=client_secret,
        public_callback_uri=public_callback,
    )


@dataclass(frozen=True)
class Settings:
    database_url: str
    app_host: str
    app_port: int
    session_ttl_hours: int
    login_rate_limit_per_min: int
    register_rate_limit_per_min: int
    credential_master_key_file: str = "/etc/multidrive/credential_master.key"
    credential_store_dir: str = "/var/lib/multidrive/credentials"
    oauth_state_ttl_minutes: int = 10
    public_base_url: str | None = None
    guest_claim_rate_limit_per_min: int = 30
    google_oauth: GoogleOAuthSettings | None = None
    onedrive_oauth: OneDriveOAuthSettings | None = None
    dropbox_oauth: DropboxOAuthSettings | None = None

    @classmethod
    def from_env(cls) -> "Settings":
        database_url = os.getenv("DATABASE_URL", "").strip()
        if not database_url:
            raise RuntimeError(
                "DATABASE_URL environment variable is required. "
                "Copy backend/.env.example to backend/.env and configure it."
            )
        raw_public_base = os.getenv("PUBLIC_BASE_URL", "").strip().rstrip("/")
        return cls(
            database_url=database_url,
            app_host=os.getenv("APP_HOST", "0.0.0.0"),
            app_port=int(os.getenv("APP_PORT", "8000")),
            session_ttl_hours=int(os.getenv("SESSION_TTL_HOURS", "168")),
            login_rate_limit_per_min=int(os.getenv("LOGIN_RATE_LIMIT_PER_MIN", "10")),
            register_rate_limit_per_min=int(os.getenv("REGISTER_RATE_LIMIT_PER_MIN", "5")),
            credential_master_key_file=os.getenv(
                "CREDENTIAL_MASTER_KEY_FILE",
                "/etc/multidrive/credential_master.key",
            ).strip(),
            credential_store_dir=os.getenv(
                "CREDENTIAL_STORE_DIR",
                "/var/lib/multidrive/credentials",
            ).strip(),
            oauth_state_ttl_minutes=int(os.getenv("OAUTH_STATE_TTL_MINUTES", "10")),
            public_base_url=raw_public_base or None,
            guest_claim_rate_limit_per_min=int(
                os.getenv("GUEST_CLAIM_RATE_LIMIT_PER_MIN", "30")
            ),
            google_oauth=load_google_oauth_settings_from_env(),
            onedrive_oauth=load_onedrive_oauth_settings_from_env(),
            dropbox_oauth=load_dropbox_oauth_settings_from_env(),
        )


def get_settings() -> Settings:
    return Settings.from_env()
