"""Common cloud-storage OAuth abstraction & provider normalization (Milestone 8)."""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from datetime import datetime

PROVIDER_GOOGLE_DRIVE = "google_drive"
PROVIDER_ONEDRIVE = "onedrive"
PROVIDER_DROPBOX = "dropbox"

SUPPORTED_PROVIDERS: tuple[str, ...] = (
    PROVIDER_GOOGLE_DRIVE,
    PROVIDER_ONEDRIVE,
    PROVIDER_DROPBOX,
)

_PROVIDER_ALIASES: dict[str, str] = {
    "google_drive": PROVIDER_GOOGLE_DRIVE,
    "google": PROVIDER_GOOGLE_DRIVE,
    "drive": PROVIDER_GOOGLE_DRIVE,
    "onedrive": PROVIDER_ONEDRIVE,
    "microsoft_onedrive": PROVIDER_ONEDRIVE,
    "microsoft": PROVIDER_ONEDRIVE,
    "dropbox": PROVIDER_DROPBOX,
}

_PROVIDER_DISPLAY_NAMES: dict[str, str] = {
    PROVIDER_GOOGLE_DRIVE: "Google Drive",
    PROVIDER_ONEDRIVE: "Microsoft OneDrive",
    PROVIDER_DROPBOX: "Dropbox",
}


def normalize_provider_key(raw: str) -> str:
    cleaned = (raw or "").strip().lower()
    if cleaned in _PROVIDER_ALIASES:
        return _PROVIDER_ALIASES[cleaned]
    raise ValueError(f"Penyedia cloud '{raw}' tidak didukung.")


def provider_display_name(provider: str) -> str:
    cleaned = (provider or "").strip().lower()
    canonical = _PROVIDER_ALIASES.get(cleaned, cleaned)
    return _PROVIDER_DISPLAY_NAMES.get(canonical, provider or "Cloud Drive")


class OAuthProviderError(RuntimeError):
    """Base error for server-side OAuth / identity failures with Indonesian message."""

    def __init__(
        self,
        message: str,
        *,
        code: str = "provider_error",
        status_code: int = 502,
    ) -> None:
        super().__init__(message)
        self.message = message
        self.code = code
        self.status_code = status_code


class OAuthConfigError(OAuthProviderError):
    def __init__(self, message: str, *, code: str = "oauth_not_configured") -> None:
        super().__init__(message, code=code, status_code=503)


class OAuthRevokedError(OAuthProviderError):
    def __init__(self, message: str, *, code: str = "oauth_revoked") -> None:
        super().__init__(message, code=code, status_code=401)


class OAuthNetworkError(OAuthProviderError):
    def __init__(self, message: str, *, code: str = "provider_network_error") -> None:
        super().__init__(message, code=code, status_code=503)


class OAuthApiError(OAuthProviderError):
    def __init__(
        self,
        message: str,
        *,
        code: str = "provider_api_error",
        status_code: int = 502,
    ) -> None:
        super().__init__(message, code=code, status_code=status_code)


@dataclass(frozen=True)
class OAuthTokenBundle:
    access_token: str
    refresh_token: str | None
    expires_at: datetime
    token_type: str
    scopes: tuple[str, ...]

    def __repr__(self) -> str:
        return (
            f"OAuthTokenBundle(has_refresh_token={bool(self.refresh_token)}, "
            f"expires_at={self.expires_at.isoformat()!r}, scopes_count={len(self.scopes)})"
        )


@dataclass(frozen=True)
class VerifiedProviderIdentity:
    remote_account_id: str
    account_email: str
    display_name: str | None = None
    kapasitas_total: int | None = None
    kapasitas_terpakai: int | None = None
    provider_metadata: dict[str, str] = field(default_factory=dict)


class CloudOAuthProvider(ABC):
    """Abstract OAuth provider interface implemented by Google Drive, OneDrive, and Dropbox."""

    @property
    @abstractmethod
    def provider_key(self) -> str:
        """Canonical provider identifier (`google_drive`, `onedrive`, `dropbox`)."""

    @property
    @abstractmethod
    def is_configured(self) -> bool:
        """Returns True when server-side OAuth client credentials are configured."""

    @property
    @abstractmethod
    def public_callback_uri(self) -> str | None:
        """Optional configured public HTTPS callback URI."""

    @abstractmethod
    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        """Builds the provider's official OAuth 2.0 authorization URL with PKCE S256."""

    @abstractmethod
    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> OAuthTokenBundle:
        """Exchanges a one-time authorization code + PKCE verifier for OAuth tokens."""

    @abstractmethod
    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> OAuthTokenBundle:
        """Refreshes an expired access token using a stored refresh token."""

    @abstractmethod
    def fetch_verified_identity(
        self, *, access_token: str
    ) -> VerifiedProviderIdentity:
        """Verifies account identity and optional initial quota with the provider."""

    @abstractmethod
    def revoke_token(self, *, token: str) -> None:
        """Best-effort token revocation on disconnect (safe no-op if unsupported)."""
