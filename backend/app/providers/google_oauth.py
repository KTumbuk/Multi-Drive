"""Official Google OAuth 2.0 + OpenID Connect + Google Drive API v3 client.

Runs strictly on the Ubuntu backend so Google OAuth client secrets, access
tokens, and refresh tokens are never sent to the Flutter client.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode

import httpx

from ..config import GoogleOAuthSettings


class GoogleProviderError(RuntimeError):
    """Base error for Google OAuth / API failures with safe Indonesian message."""

    def __init__(self, message: str, *, code: str = "provider_error", status_code: int = 502) -> None:
        super().__init__(message)
        self.message = message
        self.code = code
        self.status_code = status_code


class GoogleOAuthConfigError(GoogleProviderError):
    def __init__(self, message: str, *, code: str = "oauth_not_configured") -> None:
        super().__init__(message, code=code, status_code=503)


class GoogleOAuthRevokedError(GoogleProviderError):
    def __init__(self, message: str, *, code: str = "oauth_revoked") -> None:
        super().__init__(message, code=code, status_code=401)


class GoogleOAuthNetworkError(GoogleProviderError):
    def __init__(self, message: str, *, code: str = "provider_network_error") -> None:
        super().__init__(message, code=code, status_code=503)


class GoogleOAuthApiError(GoogleProviderError):
    def __init__(self, message: str, *, code: str = "provider_api_error", status_code: int = 502) -> None:
        super().__init__(message, code=code, status_code=status_code)


@dataclass(frozen=True)
class GoogleTokenBundle:
    access_token: str
    refresh_token: str | None
    expires_at: datetime
    token_type: str
    scopes: tuple[str, ...]

    def __repr__(self) -> str:
        return (
            f"GoogleTokenBundle(has_refresh_token={bool(self.refresh_token)}, "
            f"expires_at={self.expires_at.isoformat()!r}, scopes_count={len(self.scopes)})"
        )


@dataclass(frozen=True)
class GoogleVerifiedIdentity:
    remote_account_id: str  # Verified OpenID Connect `sub`
    account_email: str
    display_name: str | None = None
    kapasitas_total: int | None = None
    kapasitas_terpakai: int | None = None


class GoogleOAuthProvider(ABC):
    """Abstract provider interface for Google OAuth linking and verification."""

    FULL_DRIVE_SCOPE = "https://www.googleapis.com/auth/drive"
    REQUIRED_SCOPES: tuple[str, ...] = (
        "openid",
        "email",
        "profile",
        FULL_DRIVE_SCOPE,
    )

    @property
    @abstractmethod
    def is_configured(self) -> bool:
        """Returns True when server-side Google OAuth client credentials are loaded."""

    @property
    @abstractmethod
    def public_callback_uri(self) -> str | None:
        """Optional configured public HTTPS callback URI for Web OAuth clients."""

    @abstractmethod
    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        """Builds Google's official OAuth 2.0 authorization URL."""

    @abstractmethod
    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> GoogleTokenBundle:
        """Exchanges a one-time authorization code + PKCE verifier for OAuth tokens."""

    @abstractmethod
    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> GoogleTokenBundle:
        """Uses a stored refresh token to obtain a fresh access token."""

    @abstractmethod
    def verify_account_identity_and_quota(
        self,
        *,
        access_token: str,
    ) -> GoogleVerifiedIdentity:
        """Retrieves canonical OIDC `sub`, email, display name, and Drive quota."""

    def has_required_scopes(self, scopes: tuple[str, ...]) -> bool:
        return self.FULL_DRIVE_SCOPE in scopes


class HttpGoogleOAuthProvider(GoogleOAuthProvider):
    """Production Google OAuth 2.0 + Drive API v3 provider using httpx."""

    def __init__(
        self,
        settings: GoogleOAuthSettings | None,
        *,
        timeout_seconds: float = 20.0,
        http_client: httpx.Client | None = None,
    ) -> None:
        self._settings = settings
        self._timeout = timeout_seconds
        self._http_client = http_client

    @property
    def is_configured(self) -> bool:
        return self._settings is not None

    @property
    def public_callback_uri(self) -> str | None:
        return self._settings.public_callback_uri if self._settings else None

    def _require_settings(self) -> GoogleOAuthSettings:
        if self._settings is None:
            raise GoogleOAuthConfigError(
                "Konfigurasi Google OAuth pada server Multi Drive belum tersedia. "
                "Hubungi administrator server untuk menambahkan kredensial Google Cloud OAuth."
            )
        return self._settings

    def _request(self, method: str, url: str, **kwargs) -> httpx.Response:
        try:
            if self._http_client is not None:
                return self._http_client.request(method, url, timeout=self._timeout, **kwargs)
            with httpx.Client(timeout=self._timeout) as client:
                return client.request(method, url, **kwargs)
        except httpx.TimeoutException:
            raise GoogleOAuthNetworkError(
                "Waktu koneksi ke layanan Google habis. Periksa koneksi internet server lalu coba lagi.",
                code="google_timeout",
            ) from None
        except httpx.HTTPError:
            raise GoogleOAuthNetworkError(
                "Gagal menghubungi server Google. Periksa koneksi internet server lalu coba lagi.",
                code="google_network_error",
            ) from None

    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        cfg = self._require_settings()
        params: dict[str, str] = {
            "client_id": cfg.client_id,
            "redirect_uri": redirect_uri,
            "response_type": "code",
            "scope": " ".join(self.REQUIRED_SCOPES),
            "state": state,
            "code_challenge": code_challenge,
            "code_challenge_method": "S256",
            "access_type": "offline",
            "prompt": "select_account consent",
        }
        if login_hint and login_hint.strip():
            params["login_hint"] = login_hint.strip()
        separator = "&" if "?" in cfg.authorization_endpoint else "?"
        return f"{cfg.authorization_endpoint}{separator}{urlencode(params)}"

    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> GoogleTokenBundle:
        cfg = self._require_settings()
        response = self._request(
            "POST",
            cfg.token_endpoint,
            data={
                "grant_type": "authorization_code",
                "code": code,
                "client_id": cfg.client_id,
                "client_secret": cfg.client_secret,
                "redirect_uri": redirect_uri,
                "code_verifier": code_verifier,
            },
            headers={"Accept": "application/json"},
        )
        payload = self._safe_json(response)
        if response.status_code != 200:
            self._raise_token_error(response.status_code, payload)
        return self._parse_token_bundle(payload, fallback_scopes=self.REQUIRED_SCOPES)

    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> GoogleTokenBundle:
        cfg = self._require_settings()
        if not refresh_token.strip():
            raise GoogleOAuthRevokedError(
                "Refresh token tidak tersedia. Silakan lakukan otorisasi ulang akun ini.",
                code="missing_refresh_token",
            )
        response = self._request(
            "POST",
            cfg.token_endpoint,
            data={
                "grant_type": "refresh_token",
                "refresh_token": refresh_token,
                "client_id": cfg.client_id,
                "client_secret": cfg.client_secret,
            },
            headers={"Accept": "application/json"},
        )
        payload = self._safe_json(response)
        if response.status_code != 200:
            self._raise_token_error(response.status_code, payload)
        return self._parse_token_bundle(
            payload,
            fallback_refresh_token=refresh_token,
            fallback_scopes=previous_scopes or self.REQUIRED_SCOPES,
        )

    def verify_account_identity_and_quota(
        self,
        *,
        access_token: str,
    ) -> GoogleVerifiedIdentity:
        cfg = self._require_settings()
        headers = {
            "Authorization": f"Bearer {access_token}",
            "Accept": "application/json",
        }

        # 1. Verify canonical OpenID Connect identity (`sub` + `email`).
        userinfo_res = self._request("GET", cfg.userinfo_endpoint, headers=headers)
        userinfo_data = self._safe_json(userinfo_res)
        if userinfo_res.status_code == 401:
            raise GoogleOAuthRevokedError(
                "Token akses Google tidak lagi berlaku atau telah dicabut. "
                "Silakan lakukan otorisasi ulang.",
                code="userinfo_unauthorized",
            )
        if userinfo_res.status_code != 200:
            raise GoogleOAuthApiError(
                f"Gagal memverifikasi identitas akun Google (HTTP {userinfo_res.status_code}).",
                code=f"userinfo_http_{userinfo_res.status_code}",
            )

        # 2. Verify Google Drive API access & fetch quota metadata.
        drive_res = self._request(
            "GET",
            cfg.drive_about_endpoint,
            params={"fields": "user(displayName,emailAddress,permissionId),storageQuota(limit,usage)"},
            headers=headers,
        )
        drive_data = self._safe_json(drive_res)
        if drive_res.status_code == 401:
            raise GoogleOAuthRevokedError(
                "Izin Google Drive tidak lagi berlaku atau telah dicabut. "
                "Silakan lakukan otorisasi ulang.",
                code="drive_unauthorized",
            )
        if drive_res.status_code == 403:
            reason = self._extract_google_reason(drive_data)
            if reason == "accessNotConfigured":
                raise GoogleOAuthApiError(
                    "Google Drive API belum diaktifkan pada proyek Google Cloud yang digunakan.",
                    code="drive_api_not_enabled",
                    status_code=502,
                )
            raise GoogleOAuthRevokedError(
                "Izin akses ke Google Drive ditolak atau tidak mencukupi. "
                "Silakan lakukan otorisasi ulang dan setujui akses Google Drive.",
                code="drive_forbidden",
            )
        if drive_res.status_code != 200:
            raise GoogleOAuthApiError(
                f"Verifikasi Google Drive API gagal (HTTP {drive_res.status_code}).",
                code=f"drive_about_http_{drive_res.status_code}",
            )

        drive_user = drive_data.get("user") if isinstance(drive_data.get("user"), dict) else {}
        quota = drive_data.get("storageQuota") if isinstance(drive_data.get("storageQuota"), dict) else {}

        # Prefer canonical OpenID Connect `sub`; fall back to Drive permissionId only if absent.
        remote_account_id = self._first_non_empty(
            userinfo_data.get("sub"),
            drive_user.get("permissionId"),
        )
        account_email = self._first_non_empty(
            userinfo_data.get("email"),
            drive_user.get("emailAddress"),
        )
        display_name = self._first_non_empty(
            userinfo_data.get("name"),
            drive_user.get("displayName"),
        )

        if not remote_account_id or not account_email:
            raise GoogleOAuthApiError(
                "Google tidak mengembalikan identitas akun (sub dan email) yang lengkap.",
                code="incomplete_google_identity",
            )

        return GoogleVerifiedIdentity(
            remote_account_id=remote_account_id,
            account_email=account_email,
            display_name=display_name,
            kapasitas_total=self._parse_optional_non_negative_int(quota.get("limit")),
            kapasitas_terpakai=self._parse_optional_non_negative_int(quota.get("usage")),
        )

    @staticmethod
    def _parse_token_bundle(
        payload: dict,
        *,
        fallback_refresh_token: str | None = None,
        fallback_scopes: tuple[str, ...] = (),
    ) -> GoogleTokenBundle:
        access_token = str(payload.get("access_token") or "").strip()
        if not access_token:
            raise GoogleOAuthApiError(
                "Respons token dari Google tidak menyertakan access token yang valid.",
                code="missing_access_token",
            )
        refresh_raw = payload.get("refresh_token")
        refresh_token = (
            refresh_raw.strip()
            if isinstance(refresh_raw, str) and refresh_raw.strip()
            else fallback_refresh_token
        )
        expires_raw = payload.get("expires_in")
        try:
            expires_in = max(60, int(expires_raw))
        except (TypeError, ValueError):
            expires_in = 3600
        expires_at = datetime.now(timezone.utc) + timedelta(seconds=expires_in)

        token_type = str(payload.get("token_type") or "Bearer").strip() or "Bearer"
        scope_raw = payload.get("scope")
        if isinstance(scope_raw, str) and scope_raw.strip():
            scopes = tuple(s for s in scope_raw.strip().split() if s)
        else:
            scopes = fallback_scopes

        return GoogleTokenBundle(
            access_token=access_token,
            refresh_token=refresh_token,
            expires_at=expires_at,
            token_type=token_type,
            scopes=scopes,
        )

    @staticmethod
    def _raise_token_error(status_code: int, payload: dict) -> None:
        error_code = str(payload.get("error") or "").strip()
        if error_code in ("invalid_grant", "unauthorized_client") or status_code == 401:
            raise GoogleOAuthRevokedError(
                "Kode otorisasi atau otorisasi Google tidak valid, kedaluwarsa, atau telah dicabut. "
                "Silakan coba hubungkan atau otorisasi ulang.",
                code="invalid_grant",
            )
        if error_code == "invalid_client":
            raise GoogleOAuthConfigError(
                "Konfigurasi Google OAuth client_id atau client_secret pada server ditolak oleh Google.",
                code="invalid_client",
            )
        if error_code == "redirect_uri_mismatch":
            raise GoogleOAuthConfigError(
                "Redirect URI OAuth tidak cocok dengan konfigurasi Google Cloud Console.",
                code="redirect_uri_mismatch",
            )
        raise GoogleOAuthApiError(
            f"Pertukaran token Google gagal (HTTP {status_code}"
            f"{f', {error_code}' if error_code else ''}). Silakan coba lagi.",
            code=error_code or f"token_http_{status_code}",
            status_code=400 if 400 <= status_code < 500 else 502,
        )

    @staticmethod
    def _safe_json(response: httpx.Response) -> dict:
        try:
            data = response.json()
            return data if isinstance(data, dict) else {}
        except ValueError:
            return {}

    @staticmethod
    def _extract_google_reason(payload: dict) -> str | None:
        err = payload.get("error")
        if isinstance(err, dict):
            errors = err.get("errors")
            if isinstance(errors, list) and errors and isinstance(errors[0], dict):
                reason = errors[0].get("reason")
                if isinstance(reason, str):
                    return reason
        return None

    @staticmethod
    def _first_non_empty(*values) -> str | None:
        for val in values:
            if isinstance(val, str) and val.strip():
                return val.strip()
        return None

    @staticmethod
    def _parse_optional_non_negative_int(value) -> int | None:
        if value is None or value == "":
            return None
        try:
            parsed = int(value)
            return parsed if parsed >= 0 else None
        except (TypeError, ValueError):
            return None
