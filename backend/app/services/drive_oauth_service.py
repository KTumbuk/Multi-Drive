"""Domain service for Multi Drive cloud account ownership & server-managed Google OAuth.

Security invariants:
- Every query and mutation is strictly scoped to the authenticated Multi Drive
  `user_id` derived from the validated Bearer session (or bound OAuth state).
- Plaintext OAuth tokens are NEVER stored in PostgreSQL and NEVER returned to clients.
- Reauthorization verifies OIDC `sub` identity match before replacing stored
  credentials so a failed, cancelled, or mismatched attempt never overwrites
  previously valid credentials.
- Disconnecting removes only the target `drive_accounts` row (scoped by `user_id`)
  and its encrypted credential file — never touching other accounts or cloud files.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from uuid import UUID, uuid4

import psycopg
from fastapi import HTTPException, status

from ..credentials.store import (
    CredentialStoreError,
    ProviderCredentialStore,
    ProviderOAuthCredentials,
    SecretBox,
    build_credential_ref,
)
from ..providers.google_oauth import (
    GoogleOAuthProvider,
    GoogleOAuthRevokedError,
    GoogleProviderError,
)
from ..providers.oauth_base import (
    PROVIDER_DROPBOX,
    PROVIDER_GOOGLE_DRIVE,
    PROVIDER_ONEDRIVE,
    CloudOAuthProvider,
    OAuthProviderError,
    OAuthRevokedError,
    OAuthTokenBundle,
    VerifiedProviderIdentity,
    normalize_provider_key,
    provider_display_name,
)
from ..providers.provider_registry import (
    DROPBOX_CAPABILITIES,
    GOOGLE_DRIVE_CAPABILITIES,
    ONEDRIVE_CAPABILITIES,
    CloudProviderRegistry,
    ProviderCapabilities,
)
from ..schemas import (
    CloudProvidersListResponse,
    CloudProviderStatusResponse,
    DriveAccountResponse,
    DriveConnectCompleteResponse,
    GoogleConnectStartResponse,
    GoogleOAuthConfigStatusResponse,
    ProviderCapabilitiesResponse,
    ProviderConnectStartResponse,
)
from ..security import (
    generate_oauth_state,
    generate_pkce_pair,
    hash_oauth_state,
    validate_oauth_redirect_uri,
)
from .activity_service import ActivityService


class _GoogleOAuthBridge(CloudOAuthProvider):
    """Bridges existing `GoogleOAuthProvider` into the common `CloudOAuthProvider` interface."""

    def __init__(self, inner: GoogleOAuthProvider) -> None:
        self._inner = inner

    @property
    def provider_key(self) -> str:
        return PROVIDER_GOOGLE_DRIVE

    @property
    def is_configured(self) -> bool:
        return self._inner.is_configured

    @property
    def public_callback_uri(self) -> str | None:
        return self._inner.public_callback_uri

    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        return self._inner.build_authorization_url(
            redirect_uri=redirect_uri,
            state=state,
            code_challenge=code_challenge,
            login_hint=login_hint,
        )

    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> OAuthTokenBundle:
        bundle = self._inner.exchange_authorization_code(
            code=code,
            redirect_uri=redirect_uri,
            code_verifier=code_verifier,
        )
        return OAuthTokenBundle(
            access_token=bundle.access_token,
            refresh_token=bundle.refresh_token,
            expires_at=bundle.expires_at,
            token_type=bundle.token_type,
            scopes=bundle.scopes,
        )

    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> OAuthTokenBundle:
        bundle = self._inner.refresh_access_token(
            refresh_token=refresh_token,
            previous_scopes=previous_scopes,
        )
        return OAuthTokenBundle(
            access_token=bundle.access_token,
            refresh_token=bundle.refresh_token,
            expires_at=bundle.expires_at,
            token_type=bundle.token_type,
            scopes=bundle.scopes,
        )

    def fetch_verified_identity(
        self, *, access_token: str
    ) -> VerifiedProviderIdentity:
        ident = self._inner.verify_account_identity_and_quota(
            access_token=access_token
        )
        return VerifiedProviderIdentity(
            remote_account_id=ident.remote_account_id,
            account_email=ident.account_email,
            display_name=ident.display_name,
            kapasitas_total=ident.kapasitas_total,
            kapasitas_terpakai=ident.kapasitas_terpakai,
        )

    def revoke_token(self, *, token: str) -> None:
        del token


def _capabilities_to_schema(caps: ProviderCapabilities) -> ProviderCapabilitiesResponse:
    return ProviderCapabilitiesResponse(
        provider=caps.provider,
        display_name=caps.display_name,
        supports_listing=caps.supports_listing,
        supports_upload=caps.supports_upload,
        supports_download=caps.supports_download,
        supports_create_folder=caps.supports_create_folder,
        supports_rename=caps.supports_rename,
        supports_move=caps.supports_move,
        supports_delete_or_trash=caps.supports_delete_or_trash,
        supports_search=caps.supports_search,
        supports_quota=caps.supports_quota,
        supports_shared_with_me=caps.supports_shared_with_me,
        supports_workspace_export=caps.supports_workspace_export,
        delete_semantics=caps.delete_semantics,
        supported_account_types=list(caps.supported_account_types),
        limitations=list(caps.limitations),
    )


@dataclass(frozen=True)
class CallbackOutcome:
    """Structured result used by both JSON (POST) and HTML (GET) callback endpoints."""

    success: bool
    status_code: int
    title: str
    heading: str
    message: str
    response: DriveConnectCompleteResponse | None = None


class DriveOAuthService:
    """Coordinates PostgreSQL `drive_accounts`, encrypted credential store, and multi-provider OAuth."""

    def __init__(
        self,
        *,
        google_provider: GoogleOAuthProvider,
        credential_store: ProviderCredentialStore,
        secret_box: SecretBox,
        oauth_state_ttl_minutes: int = 10,
        activity_service: ActivityService | None = None,
        onedrive_provider: CloudOAuthProvider | None = None,
        dropbox_provider: CloudOAuthProvider | None = None,
        provider_registry: CloudProviderRegistry | None = None,
    ) -> None:
        self._google = google_provider
        self._oauth_providers: dict[str, CloudOAuthProvider] = {
            PROVIDER_GOOGLE_DRIVE: _GoogleOAuthBridge(google_provider),
        }
        if onedrive_provider is not None:
            self._oauth_providers[PROVIDER_ONEDRIVE] = onedrive_provider
        if dropbox_provider is not None:
            self._oauth_providers[PROVIDER_DROPBOX] = dropbox_provider
        self._registry = provider_registry or CloudProviderRegistry()
        self._credentials = credential_store
        self._secret_box = secret_box
        self._state_ttl_minutes = max(2, oauth_state_ttl_minutes)
        self._activity = activity_service or ActivityService()

    def _get_oauth_provider(self, provider: str) -> CloudOAuthProvider:
        try:
            key = normalize_provider_key(provider)
        except ValueError as exc:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=str(exc),
            ) from None
        oauth = self._oauth_providers.get(key)
        if oauth is None:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Konfigurasi OAuth {provider_display_name(key)} pada server belum tersedia.",
            )
        return oauth

    def list_providers_status(self) -> CloudProvidersListResponse:
        items: list[CloudProviderStatusResponse] = []
        default_caps = {
            PROVIDER_GOOGLE_DRIVE: GOOGLE_DRIVE_CAPABILITIES,
            PROVIDER_ONEDRIVE: ONEDRIVE_CAPABILITIES,
            PROVIDER_DROPBOX: DROPBOX_CAPABILITIES,
        }
        for key in (PROVIDER_GOOGLE_DRIVE, PROVIDER_ONEDRIVE, PROVIDER_DROPBOX):
            oauth = self._oauth_providers.get(key)
            caps = self._registry.get_capabilities(key) if self._registry else default_caps[key]
            configured = bool(oauth and oauth.is_configured)
            label = provider_display_name(key)
            msg = (
                None
                if configured
                else f"Konfigurasi {label} OAuth pada server Multi Drive belum tersedia."
            )
            items.append(
                CloudProviderStatusResponse(
                    provider=key,
                    display_name=label,
                    configured=configured,
                    message=msg,
                    capabilities=_capabilities_to_schema(caps),
                )
            )
        return CloudProvidersListResponse(providers=items)

    def get_provider_config_status(self, provider: str) -> GoogleOAuthConfigStatusResponse:
        key = normalize_provider_key(provider)
        oauth = self._oauth_providers.get(key)
        if oauth is not None and oauth.is_configured:
            return GoogleOAuthConfigStatusResponse(
                provider=key,
                configured=True,
                message=None,
            )
        return GoogleOAuthConfigStatusResponse(
            provider=key,
            configured=False,
            message=(
                f"Konfigurasi {provider_display_name(key)} OAuth pada server Multi Drive belum tersedia."
            ),
        )

    def get_google_config_status(self) -> GoogleOAuthConfigStatusResponse:
        if self._google.is_configured:
            return GoogleOAuthConfigStatusResponse(
                provider=PROVIDER_GOOGLE_DRIVE,
                configured=True,
                message=None,
            )
        return GoogleOAuthConfigStatusResponse(
            provider=PROVIDER_GOOGLE_DRIVE,
            configured=False,
            message=(
                "Konfigurasi Google OAuth pada server Multi Drive belum tersedia. "
                "Tambahkan kredensial Google Cloud OAuth ke server Ubuntu terlebih dahulu."
            ),
        )

    def list_user_drives(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
    ) -> list[DriveAccountResponse]:
        """Returns ONLY connected drives owned by [user_id]."""
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    d.drive_id,
                    d.user_id,
                    d.provider,
                    d.account_email,
                    d.remote_account_id,
                    d.kapasitas_total,
                    d.kapasitas_terpakai,
                    d.connected_at,
                    s.display_name,
                    COALESCE(s.connection_status, 'needs_auth') AS connection_status,
                    s.last_verified_at,
                    s.last_error_message
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.user_id = %s
                ORDER BY d.connected_at ASC, d.drive_id ASC
                """,
                (user_id,),
            )
            rows = cur.fetchall()
        return [self._row_to_response(row) for row in rows]

    def get_user_drive(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> DriveAccountResponse:
        """Returns one connected drive strictly owned by [user_id], or 404."""
        row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )
        return self._row_to_response(row)

    def start_provider_connect(
        self,
        conn: psycopg.Connection,
        *,
        provider: str,
        user_id: UUID,
        redirect_uri: str | None,
        login_hint: str | None = None,
    ) -> ProviderConnectStartResponse:
        """Initiates an OAuth linking attempt for Google Drive, OneDrive, or Dropbox."""
        key = normalize_provider_key(provider)
        started = self._start_provider_oauth(
            conn,
            provider=key,
            user_id=user_id,
            mode="connect",
            target_drive_id=None,
            redirect_uri=redirect_uri,
            login_hint=login_hint,
        )
        return ProviderConnectStartResponse(
            provider=key,
            authorization_url=started.authorization_url,
            state=started.state,
            expires_at=started.expires_at,
            mode=started.mode,
        )

    def start_google_connect(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        redirect_uri: str | None,
        login_hint: str | None = None,
    ) -> GoogleConnectStartResponse:
        """Initiates a new Google Drive OAuth linking attempt bound to [user_id]."""
        return self._start_provider_oauth(
            conn,
            provider=PROVIDER_GOOGLE_DRIVE,
            user_id=user_id,
            mode="connect",
            target_drive_id=None,
            redirect_uri=redirect_uri,
            login_hint=login_hint,
        )

    def start_google_reauthorize(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
        redirect_uri: str | None,
    ) -> GoogleConnectStartResponse:
        """Initiates reauthorization strictly for [drive_id] owned by [user_id] (all providers)."""
        row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )
        return self._start_provider_oauth(
            conn,
            provider=row["provider"],
            user_id=user_id,
            mode="reauthorize",
            target_drive_id=drive_id,
            redirect_uri=redirect_uri,
            login_hint=row["account_email"],
        )

    def _start_provider_oauth(
        self,
        conn: psycopg.Connection,
        *,
        provider: str,
        user_id: UUID,
        mode: str,
        target_drive_id: UUID | None,
        redirect_uri: str | None,
        login_hint: str | None,
    ) -> GoogleConnectStartResponse:
        key = normalize_provider_key(provider)
        oauth = self._get_oauth_provider(key)
        label = provider_display_name(key)
        if not oauth.is_configured:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=(
                    f"Konfigurasi {label} OAuth pada server Multi Drive belum tersedia. "
                    f"Tambahkan kredensial {label} OAuth di server Ubuntu."
                ),
            )

        try:
            validated_redirect = validate_oauth_redirect_uri(
                redirect_uri,
                public_callback_uri=oauth.public_callback_uri,
            )
        except ValueError as exc:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=str(exc),
            ) from None

        raw_state, state_hash = generate_oauth_state()
        code_verifier, code_challenge = generate_pkce_pair()
        encrypted_verifier = self._secret_box.encrypt_text(
            code_verifier,
            aad=f"multidrive:oauth_pkce:v1:{state_hash}",
        )

        now = datetime.now(timezone.utc)
        expires_at = now + timedelta(minutes=self._state_ttl_minutes)

        with conn.cursor() as cur:
            # Prune expired states opportunistically to keep the table clean.
            cur.execute(
                "DELETE FROM oauth_authorization_states WHERE expires_at < %s",
                (now - timedelta(hours=1),),
            )
            cur.execute(
                """
                INSERT INTO oauth_authorization_states (
                    state_hash,
                    user_id,
                    provider,
                    mode,
                    target_drive_id,
                    redirect_uri,
                    code_verifier_encrypted,
                    expires_at
                )
                VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
                """,
                (
                    state_hash,
                    user_id,
                    key,
                    mode,
                    target_drive_id,
                    validated_redirect,
                    encrypted_verifier,
                    expires_at,
                ),
            )
        conn.commit()

        try:
            auth_url = oauth.build_authorization_url(
                redirect_uri=validated_redirect,
                state=raw_state,
                code_challenge=code_challenge,
                login_hint=login_hint,
            )
        except (GoogleProviderError, OAuthProviderError) as exc:
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        return GoogleConnectStartResponse(
            authorization_url=auth_url,
            state=raw_state,
            expires_at=expires_at,
            mode=mode,
        )

    def complete_google_callback(
        self,
        conn: psycopg.Connection,
        *,
        state: str | None,
        code: str | None = None,
        error: str | None = None,
        expected_user_id: UUID | None = None,
    ) -> CallbackOutcome:
        return self.complete_provider_callback(
            conn,
            provider=PROVIDER_GOOGLE_DRIVE,
            state=state,
            code=code,
            error=error,
            expected_user_id=expected_user_id,
        )

    def complete_provider_callback(
        self,
        conn: psycopg.Connection,
        *,
        provider: str,
        state: str | None,
        code: str | None = None,
        error: str | None = None,
        expected_user_id: UUID | None = None,
    ) -> CallbackOutcome:
        """Completes an OAuth callback for Google Drive, OneDrive, or Dropbox."""
        key = normalize_provider_key(provider)
        oauth = self._get_oauth_provider(key)
        label = provider_display_name(key)

        raw_state = (state or "").strip()
        if len(raw_state) < 16:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_400_BAD_REQUEST,
                title="Verifikasi Keamanan Gagal",
                heading="Parameter state OAuth tidak valid",
                message=(
                    "Parameter keamanan (state) OAuth tidak valid atau tidak lengkap. "
                    "Silakan mulai ulang dari aplikasi Multi Drive."
                ),
            )

        state_hash = hash_oauth_state(raw_state)
        now = datetime.now(timezone.utc)

        with conn.cursor() as cur:
            if expected_user_id is not None:
                cur.execute(
                    """
                    UPDATE oauth_authorization_states
                    SET consumed_at = %s
                    WHERE state_hash = %s
                      AND user_id = %s
                      AND provider = %s
                      AND consumed_at IS NULL
                      AND expires_at > %s
                    RETURNING
                        state_id,
                        user_id,
                        mode,
                        target_drive_id,
                        redirect_uri,
                        code_verifier_encrypted
                    """,
                    (now, state_hash, expected_user_id, key, now),
                )
            else:
                cur.execute(
                    """
                    UPDATE oauth_authorization_states
                    SET consumed_at = %s
                    WHERE state_hash = %s
                      AND provider = %s
                      AND consumed_at IS NULL
                      AND expires_at > %s
                    RETURNING
                        state_id,
                        user_id,
                        mode,
                        target_drive_id,
                        redirect_uri,
                        code_verifier_encrypted
                    """,
                    (now, state_hash, key, now),
                )
            state_row = cur.fetchone()
        conn.commit()

        if state_row is None:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_400_BAD_REQUEST,
                title="Verifikasi Keamanan Gagal",
                heading="Sesi otorisasi tidak valid atau sudah digunakan",
                message=(
                    "State otorisasi OAuth tidak valid, sudah kedaluwarsa, atau pernah digunakan. "
                    "Silakan ulangi proses menghubungkan akun dari Multi Drive."
                ),
            )

        cleaned_error = (error or "").strip()
        if cleaned_error:
            if cleaned_error == "access_denied":
                return CallbackOutcome(
                    success=False,
                    status_code=status.HTTP_400_BAD_REQUEST,
                    title="Otorisasi Dibatalkan",
                    heading=f"Akses {label} tidak diberikan",
                    message=(
                        f"Izin akses {label} ditolak atau dibatalkan oleh pengguna. "
                        "Tidak ada perubahan yang dilakukan pada akun Anda."
                    ),
                )
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_400_BAD_REQUEST,
                title="Otorisasi Gagal",
                heading=f"{label} menolak permintaan otorisasi",
                message=(
                    f"Proses otorisasi {label} gagal ({cleaned_error}). "
                    "Silakan coba lagi dari aplikasi Multi Drive."
                ),
            )

        cleaned_code = (code or "").strip()
        if not cleaned_code:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_400_BAD_REQUEST,
                title="Callback Tidak Lengkap",
                heading="Kode otorisasi tidak ditemukan",
                message=(
                    f"Callback dari {label} tidak menyertakan kode otorisasi yang valid. "
                    "Silakan mulai ulang dari Multi Drive."
                ),
            )

        try:
            code_verifier = self._secret_box.decrypt_text(
                state_row["code_verifier_encrypted"],
                aad=f"multidrive:oauth_pkce:v1:{state_hash}",
            )
        except CredentialStoreError:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                title="Kesalahan Internal",
                heading="Gagal memverifikasi sesi PKCE",
                message="Terjadi kesalahan keamanan saat memproses otorisasi. Silakan coba lagi.",
            )

        try:
            tokens = oauth.exchange_authorization_code(
                code=cleaned_code,
                redirect_uri=state_row["redirect_uri"],
                code_verifier=code_verifier,
            )
            if key == PROVIDER_GOOGLE_DRIVE and not self._google.has_required_scopes(tokens.scopes):
                return CallbackOutcome(
                    success=False,
                    status_code=status.HTTP_400_BAD_REQUEST,
                    title="Izin Tidak Mencukupi",
                    heading="Izin akses Google Drive belum dicentang",
                    message=(
                        "Izin akses Google Drive tidak diberikan saat otorisasi. "
                        "Centang akses Google Drive pada halaman persetujuan Google lalu coba lagi."
                    ),
                )
            identity = oauth.fetch_verified_identity(access_token=tokens.access_token)
        except (GoogleProviderError, OAuthProviderError) as exc:
            return CallbackOutcome(
                success=False,
                status_code=exc.status_code,
                title=f"Otorisasi {label} Gagal",
                heading=f"Gagal menyelesaikan otorisasi {label}",
                message=exc.message,
            )

        owner_user_id: UUID = state_row["user_id"]
        mode: str = state_row["mode"]
        target_drive_id: UUID | None = state_row["target_drive_id"]

        if mode == "reauthorize":
            return self._apply_reauthorize(
                conn,
                provider=key,
                user_id=owner_user_id,
                target_drive_id=target_drive_id,
                identity=identity,
                tokens=tokens,
            )

        return self._apply_connect(
            conn,
            provider=key,
            user_id=owner_user_id,
            identity=identity,
            tokens=tokens,
        )

    def _apply_reauthorize(
        self,
        conn: psycopg.Connection,
        *,
        provider: str,
        user_id: UUID,
        target_drive_id: UUID | None,
        identity: VerifiedProviderIdentity,
        tokens: OAuthTokenBundle,
    ) -> CallbackOutcome:
        label = provider_display_name(provider)
        if target_drive_id is None:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_400_BAD_REQUEST,
                title="Otorisasi Ulang Gagal",
                heading="Target akun tidak ditemukan",
                message="Target akun drive untuk otorisasi ulang tidak valid.",
            )

        existing = self._fetch_owned_drive_row(
            conn, user_id=user_id, drive_id=target_drive_id
        )
        if existing is None:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_404_NOT_FOUND,
                title="Akun Tidak Ditemukan",
                heading="Akun drive sudah tidak tersedia",
                message=f"Akun {label} yang akan diotorisasi ulang sudah tidak ditemukan.",
            )

        if (
            existing["remote_account_id"]
            and existing["remote_account_id"] != identity.remote_account_id
        ):
            expected_email = existing["account_email"] or "akun target"
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_409_CONFLICT,
                title=f"Akun {label} Tidak Cocok",
                heading=f"Akun {label} yang dipilih berbeda",
                message=(
                    f"Akun {label} yang dipilih ({identity.account_email}) berbeda dengan "
                    f"akun yang sedang diotorisasi ulang ({expected_email}). "
                    f"Kredensial lama tidak diubah. Pilih {expected_email} saat otorisasi ulang, "
                    'atau gunakan "Tambah Akun Cloud" untuk menambahkan akun lain.'
                ),
            )

        credential_ref = existing["credential_ref"] or build_credential_ref(
            provider, target_drive_id
        )
        merged_refresh = self._merge_refresh_token(credential_ref, tokens.refresh_token)
        now = datetime.now(timezone.utc)
        meta_json = (
            json.dumps(identity.provider_metadata, separators=(",", ":"))
            if identity.provider_metadata
            else None
        )

        try:
            self._credentials.save(
                credential_ref,
                ProviderOAuthCredentials(
                    provider=provider,
                    remote_account_id=identity.remote_account_id,
                    access_token=tokens.access_token,
                    refresh_token=merged_refresh,
                    expires_at=tokens.expires_at,
                    token_type=tokens.token_type,
                    scopes=tokens.scopes,
                    updated_at=now,
                    provider_metadata=identity.provider_metadata,
                ),
            )
        except CredentialStoreError:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                title="Penyimpanan Kredensial Gagal",
                heading="Gagal menyimpan kredensial terenkripsi",
                message=f"Gagal menyimpan kredensial akun {label} di server. Silakan coba lagi.",
            )

        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE drive_accounts
                SET account_email = %s,
                    remote_account_id = %s,
                    kapasitas_total = COALESCE(%s, kapasitas_total),
                    kapasitas_terpakai = COALESCE(%s, kapasitas_terpakai)
                WHERE drive_id = %s AND user_id = %s
                """,
                (
                    identity.account_email,
                    identity.remote_account_id,
                    identity.kapasitas_total,
                    identity.kapasitas_terpakai,
                    target_drive_id,
                    user_id,
                ),
            )
            cur.execute(
                """
                INSERT INTO drive_account_states (
                    drive_id,
                    credential_ref,
                    display_name,
                    connection_status,
                    last_verified_at,
                    last_error_message,
                    provider_metadata_json,
                    updated_at
                )
                VALUES (%s, %s, %s, 'connected', %s, NULL, %s, %s)
                ON CONFLICT (drive_id)
                DO UPDATE SET
                    credential_ref = EXCLUDED.credential_ref,
                    display_name = EXCLUDED.display_name,
                    connection_status = 'connected',
                    last_verified_at = EXCLUDED.last_verified_at,
                    last_error_message = NULL,
                    provider_metadata_json = COALESCE(EXCLUDED.provider_metadata_json, drive_account_states.provider_metadata_json),
                    updated_at = EXCLUDED.updated_at
                """,
                (target_drive_id, credential_ref, identity.display_name, now, meta_json, now),
            )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            aktivitas="drive_reauthorized",
            detail={
                "provider": provider,
                "account_email": identity.account_email,
            },
            commit=False,
        )
        conn.commit()

        updated_row = self._fetch_owned_drive_row(
            conn, user_id=user_id, drive_id=target_drive_id
        )
        account = self._row_to_response(updated_row)
        msg = (
            f"Otorisasi ulang untuk {account.account_email} berhasil. "
            "Status koneksi akun kembali terhubung."
        )
        return CallbackOutcome(
            success=True,
            status_code=status.HTTP_200_OK,
            title="Otorisasi Ulang Berhasil — Multi Drive",
            heading=f"Otorisasi ulang {label} berhasil",
            message=msg,
            response=DriveConnectCompleteResponse(
                account=account,
                was_already_connected=True,
                mode="reauthorize",
                message=msg,
            ),
        )

    def _apply_connect(
        self,
        conn: psycopg.Connection,
        *,
        provider: str,
        user_id: UUID,
        identity: VerifiedProviderIdentity,
        tokens: OAuthTokenBundle,
    ) -> CallbackOutcome:
        now = datetime.now(timezone.utc)
        label = provider_display_name(provider)
        meta_json = (
            json.dumps(identity.provider_metadata, separators=(",", ":"))
            if identity.provider_metadata
            else None
        )

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT d.drive_id, s.credential_ref
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.user_id = %s
                  AND d.provider = %s
                  AND d.remote_account_id = %s
                """,
                (user_id, provider, identity.remote_account_id),
            )
            existing = cur.fetchone()

        if existing is not None:
            drive_id: UUID = existing["drive_id"]
            credential_ref: str = existing["credential_ref"] or build_credential_ref(
                provider, drive_id
            )
            merged_refresh = self._merge_refresh_token(credential_ref, tokens.refresh_token)
            try:
                self._credentials.save(
                    credential_ref,
                    ProviderOAuthCredentials(
                        provider=provider,
                        remote_account_id=identity.remote_account_id,
                        access_token=tokens.access_token,
                        refresh_token=merged_refresh,
                        expires_at=tokens.expires_at,
                        token_type=tokens.token_type,
                        scopes=tokens.scopes,
                        updated_at=now,
                        provider_metadata=identity.provider_metadata,
                    ),
                )
            except CredentialStoreError:
                return CallbackOutcome(
                    success=False,
                    status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                    title="Penyimpanan Kredensial Gagal",
                    heading="Gagal memperbarui kredensial terenkripsi",
                    message="Gagal menyimpan kredensial terenkripsi di server. Silakan coba lagi.",
                )

            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE drive_accounts
                    SET account_email = %s,
                        kapasitas_total = COALESCE(%s, kapasitas_total),
                        kapasitas_terpakai = COALESCE(%s, kapasitas_terpakai)
                    WHERE drive_id = %s AND user_id = %s
                    """,
                    (
                        identity.account_email,
                        identity.kapasitas_total,
                        identity.kapasitas_terpakai,
                        drive_id,
                        user_id,
                    ),
                )
                cur.execute(
                    """
                    INSERT INTO drive_account_states (
                        drive_id,
                        credential_ref,
                        display_name,
                        connection_status,
                        last_verified_at,
                        last_error_message,
                        provider_metadata_json,
                        updated_at
                    )
                    VALUES (%s, %s, %s, 'connected', %s, NULL, %s, %s)
                    ON CONFLICT (drive_id)
                    DO UPDATE SET
                        credential_ref = EXCLUDED.credential_ref,
                        display_name = EXCLUDED.display_name,
                        connection_status = 'connected',
                        last_verified_at = EXCLUDED.last_verified_at,
                        last_error_message = NULL,
                        provider_metadata_json = COALESCE(EXCLUDED.provider_metadata_json, drive_account_states.provider_metadata_json),
                        updated_at = EXCLUDED.updated_at
                    """,
                    (drive_id, credential_ref, identity.display_name, now, meta_json, now),
                )
            conn.commit()

            updated_row = self._fetch_owned_drive_row(
                conn, user_id=user_id, drive_id=drive_id
            )
            account = self._row_to_response(updated_row)
            msg = (
                f"Akun {account.account_email} sudah terhubung pada akun Multi Drive Anda. "
                "Kredensial dan informasi akun telah diperbarui tanpa membuat duplikat."
            )
            return CallbackOutcome(
                success=True,
                status_code=status.HTTP_200_OK,
                title="Akun Sudah Terhubung — Multi Drive",
                heading=f"Akun {label} diperbarui",
                message=msg,
                response=DriveConnectCompleteResponse(
                    account=account,
                    was_already_connected=True,
                    mode="connect",
                    message=msg,
                ),
            )

        new_drive_id = uuid4()
        credential_ref = build_credential_ref(provider, new_drive_id)
        try:
            self._credentials.save(
                credential_ref,
                ProviderOAuthCredentials(
                    provider=provider,
                    remote_account_id=identity.remote_account_id,
                    access_token=tokens.access_token,
                    refresh_token=tokens.refresh_token,
                    expires_at=tokens.expires_at,
                    token_type=tokens.token_type,
                    scopes=tokens.scopes,
                    updated_at=now,
                    provider_metadata=identity.provider_metadata,
                ),
            )
        except CredentialStoreError:
            return CallbackOutcome(
                success=False,
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                title="Penyimpanan Kredensial Gagal",
                heading="Gagal menyimpan kredensial terenkripsi",
                message="Gagal menyimpan kredensial terenkripsi di server. Silakan coba lagi.",
            )

        try:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO drive_accounts (
                        drive_id,
                        user_id,
                        provider,
                        account_email,
                        remote_account_id,
                        kapasitas_total,
                        kapasitas_terpakai,
                        connected_at
                    )
                    VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
                    """,
                    (
                        new_drive_id,
                        user_id,
                        provider,
                        identity.account_email,
                        identity.remote_account_id,
                        identity.kapasitas_total,
                        identity.kapasitas_terpakai,
                        now,
                    ),
                )
                cur.execute(
                    """
                    INSERT INTO drive_account_states (
                        drive_id,
                        credential_ref,
                        display_name,
                        connection_status,
                        last_verified_at,
                        last_error_message,
                        quota_refreshed_at,
                        quota_status,
                        provider_metadata_json,
                        updated_at
                    )
                    VALUES (%s, %s, %s, 'connected', %s, NULL, %s, %s, %s, %s)
                    """,
                    (
                        new_drive_id,
                        credential_ref,
                        identity.display_name,
                        now,
                        now
                        if (
                            identity.kapasitas_total is not None
                            and identity.kapasitas_terpakai is not None
                            and identity.kapasitas_total > 0
                            and 0 <= identity.kapasitas_terpakai <= identity.kapasitas_total
                        )
                        else None,
                        "fresh"
                        if (
                            identity.kapasitas_total is not None
                            and identity.kapasitas_terpakai is not None
                            and identity.kapasitas_total > 0
                            and 0 <= identity.kapasitas_terpakai <= identity.kapasitas_total
                        )
                        else "unavailable",
                        meta_json,
                        now,
                    ),
                )
            self._activity.record_activity(
                conn,
                user_id=user_id,
                aktivitas="drive_connected",
                detail={
                    "provider": provider,
                    "account_email": identity.account_email,
                },
                commit=False,
            )
            conn.commit()
        except Exception:
            conn.rollback()
            self._safe_delete_credential(credential_ref)
            raise

        created_row = self._fetch_owned_drive_row(
            conn, user_id=user_id, drive_id=new_drive_id
        )
        account = self._row_to_response(created_row)
        msg = f"Akun {label} {account.account_email} berhasil dihubungkan ke akun Multi Drive Anda."
        return CallbackOutcome(
            success=True,
            status_code=status.HTTP_200_OK,
            title="Berhasil Terhubung — Multi Drive",
            heading=f"Akun {label} terhubung",
            message=msg,
            response=DriveConnectCompleteResponse(
                account=account,
                was_already_connected=False,
                mode="connect",
                message=msg,
            ),
        )

    def verify_user_drive(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> DriveAccountResponse:
        """Verifies server-side credentials for ONE owned drive and refreshes token if needed."""
        row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )

        provider = row["provider"]
        label = provider_display_name(provider)
        oauth = self._get_oauth_provider(provider)
        credential_ref = row["credential_ref"] or build_credential_ref(provider, drive_id)
        try:
            creds = self._credentials.load(credential_ref)
        except CredentialStoreError:
            return self._persist_drive_status(
                conn,
                user_id=user_id,
                drive_id=drive_id,
                credential_ref=credential_ref,
                display_name=row["display_name"],
                connection_status="needs_auth",
                error_message=(
                    "Kredensial terenkripsi di server tidak dapat dibaca. "
                    "Silakan lakukan otorisasi ulang."
                ),
            )

        if creds is None:
            return self._persist_drive_status(
                conn,
                user_id=user_id,
                drive_id=drive_id,
                credential_ref=credential_ref,
                display_name=row["display_name"],
                connection_status="needs_auth",
                error_message=(
                    f"Kredensial {label} untuk akun ini belum tersimpan di server. "
                    "Silakan lakukan otorisasi ulang."
                ),
            )

        active_creds = creds
        refreshed_in_pass = False

        if active_creds.is_expired():
            if not active_creds.has_refresh_token:
                return self._persist_drive_status(
                    conn,
                    user_id=user_id,
                    drive_id=drive_id,
                    credential_ref=credential_ref,
                    display_name=row["display_name"],
                    connection_status="needs_auth",
                    error_message=(
                        "Token akses telah kedaluwarsa dan tidak memiliki refresh token. "
                        "Silakan lakukan otorisasi ulang."
                    ),
                )
            try:
                active_creds = self._refresh_and_persist(
                    oauth, credential_ref, active_creds
                )
                refreshed_in_pass = True
            except (OAuthRevokedError, GoogleProviderError, OAuthProviderError) as exc:
                is_revoked = isinstance(exc, (OAuthRevokedError, GoogleOAuthRevokedError)) or getattr(exc, "code", "") == "oauth_revoked"
                return self._persist_drive_status(
                    conn,
                    user_id=user_id,
                    drive_id=drive_id,
                    credential_ref=credential_ref,
                    display_name=row["display_name"],
                    connection_status="needs_auth" if is_revoked else "connection_failed",
                    error_message=exc.message,
                )

        try:
            identity = oauth.fetch_verified_identity(access_token=active_creds.access_token)
            if provider == PROVIDER_GOOGLE_DRIVE and not self._google.has_required_scopes(active_creds.scopes):
                return self._persist_drive_status(
                    conn,
                    user_id=user_id,
                    drive_id=drive_id,
                    credential_ref=credential_ref,
                    display_name=identity.display_name or row["display_name"],
                    connection_status="needs_auth",
                    error_message=(
                        "Izin akun ini belum mencakup akses Google Drive yang dibutuhkan. "
                        "Klik Otorisasi Ulang untuk memperbarui izin."
                    ),
                )
            return self._persist_verified_drive(
                conn,
                user_id=user_id,
                drive_id=drive_id,
                credential_ref=credential_ref,
                identity=identity,
            )
        except (OAuthRevokedError, GoogleProviderError, OAuthProviderError) as exc:
            is_revoked = isinstance(exc, (OAuthRevokedError, GoogleOAuthRevokedError)) or getattr(exc, "code", "") == "oauth_revoked"
            if is_revoked and not refreshed_in_pass and active_creds.has_refresh_token:
                try:
                    active_creds = self._refresh_and_persist(
                        oauth, credential_ref, active_creds
                    )
                    identity = oauth.fetch_verified_identity(
                        access_token=active_creds.access_token
                    )
                    return self._persist_verified_drive(
                        conn,
                        user_id=user_id,
                        drive_id=drive_id,
                        credential_ref=credential_ref,
                        identity=identity,
                    )
                except (OAuthRevokedError, GoogleProviderError, OAuthProviderError) as refresh_exc:
                    r_revoked = isinstance(refresh_exc, (OAuthRevokedError, GoogleOAuthRevokedError)) or getattr(refresh_exc, "code", "") == "oauth_revoked"
                    return self._persist_drive_status(
                        conn,
                        user_id=user_id,
                        drive_id=drive_id,
                        credential_ref=credential_ref,
                        display_name=row["display_name"],
                        connection_status="needs_auth" if r_revoked else "connection_failed",
                        error_message=refresh_exc.message,
                    )
            return self._persist_drive_status(
                conn,
                user_id=user_id,
                drive_id=drive_id,
                credential_ref=credential_ref,
                display_name=row["display_name"],
                connection_status="needs_auth" if is_revoked else "connection_failed",
                error_message=exc.message,
            )

    def disconnect_user_drive(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> str:
        """Disconnects ONE owned drive without affecting other accounts or cloud files."""
        row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )

        provider = row["provider"]
        label = provider_display_name(provider)
        credential_ref = row["credential_ref"] or build_credential_ref(provider, drive_id)
        account_label = row["account_email"] or str(drive_id)

        with conn.cursor() as cur:
            cur.execute(
                """
                DELETE FROM drive_accounts
                WHERE drive_id = %s AND user_id = %s
                """,
                (drive_id, user_id),
            )
            deleted = cur.rowcount
        if deleted > 0:
            self._activity.record_activity(
                conn,
                user_id=user_id,
                aktivitas="drive_disconnected",
                detail={
                    "provider": provider,
                    "account_email": account_label,
                },
                commit=False,
            )
        conn.commit()

        if deleted == 0:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )

        self._safe_delete_credential(credential_ref)
        return (
            f"Koneksi akun {account_label} berhasil diputuskan dari Multi Drive. "
            f"File di {label} Anda tidak dihapus."
        )

    def _refresh_and_persist(
        self,
        oauth: CloudOAuthProvider,
        credential_ref: str,
        current: ProviderOAuthCredentials,
    ) -> ProviderOAuthCredentials:
        refreshed = oauth.refresh_access_token(
            refresh_token=current.refresh_token or "",
            previous_scopes=current.scopes,
        )
        now = datetime.now(timezone.utc)
        updated = ProviderOAuthCredentials(
            provider=current.provider,
            remote_account_id=current.remote_account_id,
            access_token=refreshed.access_token,
            refresh_token=refreshed.refresh_token or current.refresh_token,
            expires_at=refreshed.expires_at,
            token_type=refreshed.token_type,
            scopes=refreshed.scopes,
            updated_at=now,
            provider_metadata=current.provider_metadata,
        )
        self._credentials.save(credential_ref, updated)
        return updated

    def _merge_refresh_token(
        self,
        credential_ref: str,
        incoming_refresh: str | None,
    ) -> str | None:
        if incoming_refresh and incoming_refresh.strip():
            return incoming_refresh.strip()
        try:
            existing = self._credentials.load(credential_ref)
            if existing and existing.has_refresh_token:
                return existing.refresh_token
        except CredentialStoreError:
            pass
        return None

    def _persist_verified_drive(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
        credential_ref: str,
        identity: GoogleVerifiedIdentity,
    ) -> DriveAccountResponse:
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE drive_accounts
                SET account_email = %s,
                    kapasitas_total = COALESCE(%s, kapasitas_total),
                    kapasitas_terpakai = COALESCE(%s, kapasitas_terpakai)
                WHERE drive_id = %s AND user_id = %s
                """,
                (
                    identity.account_email,
                    identity.kapasitas_total,
                    identity.kapasitas_terpakai,
                    drive_id,
                    user_id,
                ),
            )
            cur.execute(
                """
                INSERT INTO drive_account_states (
                    drive_id,
                    credential_ref,
                    display_name,
                    connection_status,
                    last_verified_at,
                    last_error_message,
                    updated_at
                )
                VALUES (%s, %s, %s, 'connected', %s, NULL, %s)
                ON CONFLICT (drive_id)
                DO UPDATE SET
                    display_name = EXCLUDED.display_name,
                    connection_status = 'connected',
                    last_verified_at = EXCLUDED.last_verified_at,
                    last_error_message = NULL,
                    updated_at = EXCLUDED.updated_at
                """,
                (drive_id, credential_ref, identity.display_name, now, now),
            )
        conn.commit()
        updated = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        return self._row_to_response(updated)

    def _persist_drive_status(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
        credential_ref: str,
        display_name: str | None,
        connection_status: str,
        error_message: str,
    ) -> DriveAccountResponse:
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO drive_account_states (
                    drive_id,
                    credential_ref,
                    display_name,
                    connection_status,
                    last_error_message,
                    updated_at
                )
                VALUES (%s, %s, %s, %s, %s, %s)
                ON CONFLICT (drive_id)
                DO UPDATE SET
                    connection_status = EXCLUDED.connection_status,
                    last_error_message = EXCLUDED.last_error_message,
                    updated_at = EXCLUDED.updated_at
                """,
                (drive_id, credential_ref, display_name, connection_status, error_message, now),
            )
        conn.commit()
        updated = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        return self._row_to_response(updated)

    def _fetch_owned_drive_row(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    d.drive_id,
                    d.user_id,
                    d.provider,
                    d.account_email,
                    d.remote_account_id,
                    d.kapasitas_total,
                    d.kapasitas_terpakai,
                    d.connected_at,
                    s.credential_ref,
                    s.display_name,
                    COALESCE(s.connection_status, 'needs_auth') AS connection_status,
                    s.last_verified_at,
                    s.last_error_message
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.drive_id = %s AND d.user_id = %s
                """,
                (drive_id, user_id),
            )
            return cur.fetchone()

    def _safe_delete_credential(self, credential_ref: str) -> None:
        try:
            self._credentials.delete(credential_ref)
        except CredentialStoreError:
            pass

    @staticmethod
    def _row_to_response(row: dict) -> DriveAccountResponse:
        return DriveAccountResponse(
            drive_id=row["drive_id"],
            user_id=row["user_id"],
            provider=row["provider"],
            account_email=row["account_email"],
            remote_account_id=row["remote_account_id"],
            display_name=row["display_name"],
            kapasitas_total=row["kapasitas_total"],
            kapasitas_terpakai=row["kapasitas_terpakai"],
            connected_at=row["connected_at"],
            connection_status=row["connection_status"],
            last_verified_at=row["last_verified_at"],
            last_error_message=row["last_error_message"],
        )
