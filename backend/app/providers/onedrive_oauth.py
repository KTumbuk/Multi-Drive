"""Microsoft OneDrive OAuth 2.0 + Microsoft Graph identity client (Milestone 8)."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode

import httpx

from ..config import OneDriveOAuthSettings
from .oauth_base import (
    PROVIDER_ONEDRIVE,
    CloudOAuthProvider,
    OAuthApiError,
    OAuthConfigError,
    OAuthNetworkError,
    OAuthRevokedError,
    OAuthTokenBundle,
    VerifiedProviderIdentity,
)


class HttpOneDriveOAuthProvider(CloudOAuthProvider):
    """Server-side Microsoft Identity Platform OAuth 2.0 + Microsoft Graph client."""

    REQUIRED_SCOPES: tuple[str, ...] = (
        "offline_access",
        "User.Read",
        "Files.ReadWrite",
    )

    def __init__(
        self,
        settings: OneDriveOAuthSettings | None,
        *,
        timeout_seconds: float = 15.0,
        http_client: httpx.Client | None = None,
    ) -> None:
        self._settings = settings
        self._timeout = timeout_seconds
        self._client = http_client

    @property
    def provider_key(self) -> str:
        return PROVIDER_ONEDRIVE

    @property
    def is_configured(self) -> bool:
        return self._settings is not None

    @property
    def public_callback_uri(self) -> str | None:
        return self._settings.public_callback_uri if self._settings else None

    def _require_settings(self) -> OneDriveOAuthSettings:
        if self._settings is None:
            raise OAuthConfigError(
                "Konfigurasi Microsoft OneDrive OAuth pada server Multi Drive belum tersedia. "
                "Tambahkan ONEDRIVE_OAUTH_CLIENT_ID dan ONEDRIVE_OAUTH_CLIENT_SECRET di server."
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
        cfg = self._require_settings()
        params: dict[str, str] = {
            "client_id": cfg.client_id,
            "response_type": "code",
            "redirect_uri": redirect_uri,
            "response_mode": "query",
            "scope": " ".join(self.REQUIRED_SCOPES),
            "state": state,
            "code_challenge": code_challenge,
            "code_challenge_method": "S256",
            "prompt": "select_account",
        }
        if login_hint and login_hint.strip():
            params["login_hint"] = login_hint.strip()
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
                "scope": " ".join(self.REQUIRED_SCOPES),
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
                "scope": " ".join(self.REQUIRED_SCOPES),
            },
        )
        return self._parse_token_response(payload, fallback_scopes=previous_scopes)

    def fetch_verified_identity(
        self, *, access_token: str
    ) -> VerifiedProviderIdentity:
        cfg = self._require_settings()
        me = self._get_json(cfg.userinfo_endpoint, access_token=access_token)
        user_id = str(me.get("id") or "").strip()
        email = str(me.get("mail") or me.get("userPrincipalName") or "").strip()
        display_name = str(me.get("displayName") or "").strip() or None
        if not user_id or not email:
            raise OAuthApiError(
                "Identitas akun Microsoft OneDrive tidak lengkap dari Microsoft Graph."
            )

        provider_metadata: dict[str, str] = {}
        kapasitas_total: int | None = None
        kapasitas_terpakai: int | None = None
        try:
            drive_info = self._get_json(cfg.drive_endpoint, access_token=access_token)
            drive_id = str(drive_info.get("id") or "").strip()
            drive_type = str(drive_info.get("driveType") or "").strip()
            if drive_id:
                provider_metadata["drive_id"] = drive_id
            if drive_type:
                provider_metadata["drive_type"] = drive_type
            quota = drive_info.get("quota")
            if isinstance(quota, dict):
                kapasitas_total = self._opt_nonneg_int(quota.get("total"))
                kapasitas_terpakai = self._opt_nonneg_int(quota.get("used"))
        except OAuthApiError:
            pass

        return VerifiedProviderIdentity(
            remote_account_id=user_id,
            account_email=email,
            display_name=display_name,
            kapasitas_total=kapasitas_total,
            kapasitas_terpakai=kapasitas_terpakai,
            provider_metadata=provider_metadata,
        )

    def revoke_token(self, *, token: str) -> None:
        # Microsoft Identity Platform does not provide a consumer OAuth token
        # revocation endpoint; server-side deletion of encrypted credentials completes disconnect.
        del token

    def _post_form(self, url: str, *, data: dict[str, str]) -> dict:
        try:
            resp = self._send_request("POST", url, data=data)
        except httpx.TimeoutException:
            raise OAuthNetworkError(
                "Koneksi ke server Microsoft OAuth melebihi batas waktu."
            ) from None
        except httpx.RequestError:
            raise OAuthNetworkError(
                "Server tidak dapat menghubungi Microsoft OAuth saat ini."
            ) from None

        try:
            body = resp.json()
        except ValueError:
            body = {}

        if resp.status_code >= 400:
            err_code = str(body.get("error") or "").strip().lower()
            err_desc = str(body.get("error_description") or "").lower()
            if err_code == "invalid_grant" or "aadsts70008" in err_desc or "aadsts50173" in err_desc:
                raise OAuthRevokedError(
                    "Otorisasi Microsoft OneDrive telah kedaluwarsa atau dicabut. "
                    "Silakan lakukan otorisasi ulang."
                )
            if err_code in {"invalid_client", "unauthorized_client"}:
                raise OAuthConfigError(
                    "Konfigurasi client_id atau client_secret Microsoft OneDrive tidak valid."
                )
            raise OAuthApiError(
                "Gagal memproses otorisasi Microsoft OneDrive. Silakan coba lagi.",
                status_code=502,
            )

        if not isinstance(body, dict):
            raise OAuthApiError("Respons token Microsoft OneDrive tidak valid.")
        return body

    def _get_json(self, url: str, *, access_token: str) -> dict:
        try:
            resp = self._send_request(
                "GET",
                url,
                headers={"Authorization": f"Bearer {access_token}"},
            )
        except httpx.TimeoutException:
            raise OAuthNetworkError(
                "Koneksi ke Microsoft Graph melebihi batas waktu."
            ) from None
        except httpx.RequestError:
            raise OAuthNetworkError(
                "Server tidak dapat menghubungi Microsoft Graph saat ini."
            ) from None

        if resp.status_code == 401:
            raise OAuthRevokedError(
                "Token akses Microsoft OneDrive tidak valid atau telah dicabut."
            )
        if resp.status_code >= 400:
            raise OAuthApiError(
                "Gagal membaca informasi akun dari Microsoft Graph.",
                status_code=502,
            )
        try:
            body = resp.json()
        except ValueError:
            raise OAuthApiError("Respons JSON Microsoft Graph tidak valid.") from None
        if not isinstance(body, dict):
            raise OAuthApiError("Format data Microsoft Graph tidak sesuai.")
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
            raise OAuthApiError("Microsoft tidak mengembalikan access_token.")
        refresh_raw = payload.get("refresh_token")
        refresh_token = (
            str(refresh_raw).strip()
            if isinstance(refresh_raw, str) and refresh_raw.strip()
            else None
        )
        expires_in = int(payload.get("expires_in") or 3600)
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
