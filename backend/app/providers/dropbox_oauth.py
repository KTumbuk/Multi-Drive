"""Dropbox OAuth 2.0 + Account/Space API client (Milestone 8)."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode

import httpx

from ..config import DropboxOAuthSettings
from .oauth_base import (
    PROVIDER_DROPBOX,
    CloudOAuthProvider,
    OAuthApiError,
    OAuthConfigError,
    OAuthNetworkError,
    OAuthRevokedError,
    OAuthTokenBundle,
    VerifiedProviderIdentity,
)


class HttpDropboxOAuthProvider(CloudOAuthProvider):
    """Server-side Dropbox OAuth 2.0 (PKCE + offline refresh) client."""

    REQUIRED_SCOPES: tuple[str, ...] = (
        "account_info.read",
        "files.metadata.read",
        "files.metadata.write",
        "files.content.read",
        "files.content.write",
    )

    def __init__(
        self,
        settings: DropboxOAuthSettings | None,
        *,
        timeout_seconds: float = 15.0,
        http_client: httpx.Client | None = None,
    ) -> None:
        self._settings = settings
        self._timeout = timeout_seconds
        self._client = http_client

    @property
    def provider_key(self) -> str:
        return PROVIDER_DROPBOX

    @property
    def is_configured(self) -> bool:
        return self._settings is not None

    @property
    def public_callback_uri(self) -> str | None:
        return self._settings.public_callback_uri if self._settings else None

    def _require_settings(self) -> DropboxOAuthSettings:
        if self._settings is None:
            raise OAuthConfigError(
                "Konfigurasi Dropbox OAuth pada server Multi Drive belum tersedia. "
                "Tambahkan DROPBOX_OAUTH_CLIENT_ID dan DROPBOX_OAUTH_CLIENT_SECRET di server."
            )
        return self._settings

    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        del login_hint
        cfg = self._require_settings()
        params: dict[str, str] = {
            "client_id": cfg.client_id,
            "response_type": "code",
            "redirect_uri": redirect_uri,
            "token_access_type": "offline",
            "state": state,
            "code_challenge": code_challenge,
            "code_challenge_method": "S256",
        }
        return f"{cfg.authorization_endpoint}?{urlencode(params)}"

    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> OAuthTokenBundle:
        cfg = self._require_settings()
        payload = self._post_form(
            cfg.token_endpoint,
            data={
                "client_id": cfg.client_id,
                "client_secret": cfg.client_secret,
                "code": code,
                "redirect_uri": redirect_uri,
                "grant_type": "authorization_code",
                "code_verifier": code_verifier,
            },
        )
        return self._parse_token_response(payload)

    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> OAuthTokenBundle:
        cfg = self._require_settings()
        payload = self._post_form(
            cfg.token_endpoint,
            data={
                "client_id": cfg.client_id,
                "client_secret": cfg.client_secret,
                "refresh_token": refresh_token,
                "grant_type": "refresh_token",
            },
        )
        return self._parse_token_response(payload, fallback_scopes=previous_scopes)

    def fetch_verified_identity(
        self, *, access_token: str
    ) -> VerifiedProviderIdentity:
        cfg = self._require_settings()
        account = self._post_api_json(cfg.account_endpoint, access_token=access_token)
        account_id = str(account.get("account_id") or "").strip()
        email = str(account.get("email") or "").strip()
        name_obj = account.get("name")
        display_name = (
            str(name_obj.get("display_name") or "").strip() or None
            if isinstance(name_obj, dict)
            else None
        )
        if not account_id or not email:
            raise OAuthApiError("Identitas akun Dropbox tidak lengkap dari API Dropbox.")

        kapasitas_total: int | None = None
        kapasitas_terpakai: int | None = None
        try:
            usage = self._post_api_json(cfg.space_usage_endpoint, access_token=access_token)
            kapasitas_terpakai = self._opt_nonneg_int(usage.get("used"))
            alloc = usage.get("allocation")
            if isinstance(alloc, dict):
                kapasitas_total = self._opt_nonneg_int(alloc.get("allocated"))
        except OAuthApiError:
            pass

        return VerifiedProviderIdentity(
            remote_account_id=account_id,
            account_email=email,
            display_name=display_name,
            kapasitas_total=kapasitas_total,
            kapasitas_terpakai=kapasitas_terpakai,
        )

    def revoke_token(self, *, token: str) -> None:
        if not self._settings or not token.strip():
            return
        try:
            self._send_request(
                "POST",
                self._settings.revocation_endpoint,
                headers={"Authorization": f"Bearer {token}"},
            )
        except Exception:
            pass

    def _post_form(self, url: str, *, data: dict[str, str]) -> dict:
        try:
            resp = self._send_request("POST", url, data=data)
        except httpx.TimeoutException:
            raise OAuthNetworkError(
                "Koneksi ke server Dropbox OAuth melebihi batas waktu."
            ) from None
        except httpx.RequestError:
            raise OAuthNetworkError(
                "Server tidak dapat menghubungi Dropbox OAuth saat ini."
            ) from None

        try:
            body = resp.json()
        except ValueError:
            body = {}

        if resp.status_code >= 400:
            err_code = str(body.get("error") or "").strip().lower()
            if err_code in {"invalid_grant", "expired_access_token", "invalid_access_token"}:
                raise OAuthRevokedError(
                    "Otorisasi Dropbox telah kedaluwarsa atau dicabut. "
                    "Silakan lakukan otorisasi ulang."
                )
            if err_code in {"invalid_client", "unauthorized_client"}:
                raise OAuthConfigError(
                    "Konfigurasi client_id atau client_secret Dropbox tidak valid."
                )
            raise OAuthApiError(
                "Gagal memproses otorisasi Dropbox. Silakan coba lagi.",
                status_code=502,
            )

        if not isinstance(body, dict):
            raise OAuthApiError("Respons token Dropbox tidak valid.")
        return body

    def _post_api_json(self, url: str, *, access_token: str) -> dict:
        try:
            resp = self._send_request(
                "POST",
                url,
                headers={"Authorization": f"Bearer {access_token}"},
            )
        except httpx.TimeoutException:
            raise OAuthNetworkError(
                "Koneksi ke API Dropbox melebihi batas waktu."
            ) from None
        except httpx.RequestError:
            raise OAuthNetworkError(
                "Server tidak dapat menghubungi API Dropbox saat ini."
            ) from None

        if resp.status_code == 401:
            raise OAuthRevokedError(
                "Token akses Dropbox tidak valid atau telah dicabut."
            )
        if resp.status_code >= 400:
            raise OAuthApiError(
                "Gagal membaca informasi akun dari API Dropbox.",
                status_code=502,
            )
        try:
            body = resp.json()
        except ValueError:
            raise OAuthApiError("Respons JSON API Dropbox tidak valid.") from None
        if not isinstance(body, dict):
            raise OAuthApiError("Format data API Dropbox tidak sesuai.")
        return body

    def _send_request(
        self,
        method: str,
        url: str,
        *,
        data: dict[str, str] | None = None,
        headers: dict[str, str] | None = None,
    ) -> httpx.Response:
        if self._client is not None:
            return self._client.request(
                method, url, data=data, headers=headers, timeout=self._timeout
            )
        with httpx.Client(timeout=self._timeout) as client:
            return client.request(method, url, data=data, headers=headers)

    def _parse_token_response(
        self,
        payload: dict,
        *,
        fallback_scopes: tuple[str, ...] = (),
    ) -> OAuthTokenBundle:
        access_token = str(payload.get("access_token") or "").strip()
        if not access_token:
            raise OAuthApiError("Dropbox tidak mengembalikan access_token.")
        refresh_raw = payload.get("refresh_token")
        refresh_token = (
            str(refresh_raw).strip()
            if isinstance(refresh_raw, str) and refresh_raw.strip()
            else None
        )
        expires_in = int(payload.get("expires_in") or 14400)
        expires_at = datetime.now(timezone.utc) + timedelta(seconds=max(60, expires_in))
        scope_str = str(payload.get("scope") or "").strip()
        scopes = (
            tuple(s for s in scope_str.split() if s)
            if scope_str
            else (fallback_scopes or self.REQUIRED_SCOPES)
        )
        token_type = str(payload.get("token_type") or "Bearer").strip() or "Bearer"
        return OAuthTokenBundle(
            access_token=access_token,
            refresh_token=refresh_token,
            expires_at=expires_at,
            token_type=token_type,
            scopes=scopes,
        )

    @staticmethod
    def _opt_nonneg_int(raw: object) -> int | None:
        if raw is None:
            return None
        try:
            val = int(raw)  # type: ignore[arg-type]
            return val if val >= 0 else None
        except (TypeError, ValueError):
            return None
