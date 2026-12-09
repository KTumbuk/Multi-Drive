"""FastAPI application entrypoint for Multi Drive backend."""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request, status
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from .config import Settings, get_settings
from .credentials.store import (
    EncryptedFileCredentialStore,
    ProviderCredentialStore,
    SecretBox,
    load_master_key_from_file,
)
from .db import DatabasePool
from .providers.dropbox_oauth import HttpDropboxOAuthProvider
from .providers.google_drive_adapter import CloudDriveProviderAdapter
from .providers.google_oauth import GoogleOAuthProvider, HttpGoogleOAuthProvider
from .providers.oauth_base import CloudOAuthProvider
from .providers.onedrive_oauth import HttpOneDriveOAuthProvider
from .providers.provider_registry import CloudProviderRegistry
from .routers import activities, auth, capacity, drives, guest_links, items, shares
from .security import SlidingWindowRateLimiter
from .services.activity_service import ActivityService
from .services.capacity_service import CapacityService
from .services.drive_oauth_service import DriveOAuthService
from .services.file_manager_service import FileManagerService
from .services.guest_link_service import GuestLinkService
from .services.sharing_service import SharingService

logger = logging.getLogger("multidrive.backend")


def _extract_validation_message(exc: RequestValidationError) -> str:
    errors = exc.errors()
    if not errors:
        return "Data masukan tidak valid. Periksa kembali isian Anda."
    first = errors[0]
    msg = str(first.get("msg", "")).strip()
    if msg.startswith("Value error, "):
        return msg.removeprefix("Value error, ")
    loc = first.get("loc", ())
    field_name = str(loc[-1]) if loc else ""
    field_labels = {
        "nama": "Nama lengkap",
        "email": "Email",
        "password": "Kata sandi",
        "konfirmasi_password": "Konfirmasi kata sandi",
        "redirect_uri": "Redirect URI",
        "state": "State OAuth",
        "code": "Kode otorisasi",
        "name": "Nama item",
        "drive_id": "Akun drive",
        "q": "Kata kunci pencarian",
        "item_id": "Item",
        "recipient_email": "Email penerima",
        "permissions": "Izin kolaborator",
        "is_private": "Status privat",
        "batas_unduhan": "Batas klaim Guest",
        "nama_guest": "Nama Guest",
        "idempotency_key": "Kunci idempotensi",
    }
    label = field_labels.get(field_name, field_name)
    err_type = first.get("type", "")
    if err_type == "missing":
        return f"{label} wajib diisi."
    if err_type == "string_too_short":
        return f"{label} terlalu pendek."
    if err_type == "string_too_long":
        return f"{label} terlalu panjang."
    if err_type == "extra_forbidden":
        return f"Field '{field_name}' tidak diizinkan dalam permintaan ini."
    return msg or "Data masukan tidak valid. Periksa kembali isian Anda."


def create_app(
    settings: Settings | None = None,
    *,
    secret_box: SecretBox | None = None,
    credential_store: ProviderCredentialStore | None = None,
    google_provider: GoogleOAuthProvider | None = None,
    onedrive_provider: CloudOAuthProvider | None = None,
    dropbox_provider: CloudOAuthProvider | None = None,
    drive_adapter: CloudDriveProviderAdapter | None = None,
) -> FastAPI:
    resolved_settings = settings or get_settings()

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        resolved_secret_box = secret_box or SecretBox(
            load_master_key_from_file(resolved_settings.credential_master_key_file)
        )
        resolved_cred_store = credential_store or EncryptedFileCredentialStore(
            store_dir=resolved_settings.credential_store_dir,
            secret_box=resolved_secret_box,
        )
        resolved_google = google_provider or HttpGoogleOAuthProvider(
            resolved_settings.google_oauth
        )
        resolved_onedrive = onedrive_provider or HttpOneDriveOAuthProvider(
            resolved_settings.onedrive_oauth
        )
        resolved_dropbox = dropbox_provider or HttpDropboxOAuthProvider(
            resolved_settings.dropbox_oauth
        )
        provider_registry = (
            drive_adapter
            if isinstance(drive_adapter, CloudProviderRegistry)
            else CloudProviderRegistry(
                google_adapter=drive_adapter,
            )
        )
        resolved_adapter: CloudDriveProviderAdapter = drive_adapter or provider_registry
        activity_service = ActivityService()
        drive_oauth_service = DriveOAuthService(
            google_provider=resolved_google,
            onedrive_provider=resolved_onedrive,
            dropbox_provider=resolved_dropbox,
            provider_registry=provider_registry,
            credential_store=resolved_cred_store,
            secret_box=resolved_secret_box,
            oauth_state_ttl_minutes=resolved_settings.oauth_state_ttl_minutes,
            activity_service=activity_service,
        )

        db_pool = DatabasePool(resolved_settings.database_url)
        db_pool.open()
        sharing_service = SharingService(activity_hook=activity_service)
        file_manager_service = FileManagerService(
            db_pool=db_pool,
            adapter=resolved_adapter,
            credential_store=resolved_cred_store,
            google_oauth_provider=resolved_google,
            google_oauth_settings=resolved_settings.google_oauth,
            onedrive_oauth_provider=resolved_onedrive,
            dropbox_oauth_provider=resolved_dropbox,
            onedrive_oauth_settings=resolved_settings.onedrive_oauth,
            dropbox_oauth_settings=resolved_settings.dropbox_oauth,
            sharing_service=sharing_service,
            activity_service=activity_service,
        )
        capacity_service = CapacityService(
            db_pool=db_pool,
            file_manager_service=file_manager_service,
            adapter=resolved_adapter,
        )
        guest_link_service = GuestLinkService(
            db_pool=db_pool,
            file_manager_service=file_manager_service,
            activity_service=activity_service,
            public_base_url=resolved_settings.public_base_url,
        )

        app.state.settings = resolved_settings
        app.state.db_pool = db_pool
        app.state.rate_limiter = SlidingWindowRateLimiter(window_seconds=60)
        app.state.secret_box = resolved_secret_box
        app.state.credential_store = resolved_cred_store
        app.state.google_provider = resolved_google
        app.state.drive_adapter = resolved_adapter
        app.state.activity_service = activity_service
        app.state.drive_oauth_service = drive_oauth_service
        app.state.sharing_service = sharing_service
        app.state.file_manager_service = file_manager_service
        app.state.capacity_service = capacity_service
        app.state.guest_link_service = guest_link_service
        logger.info(
            "Multi Drive backend started (google_oauth_configured=%s).",
            resolved_google.is_configured,
        )
        try:
            yield
        finally:
            db_pool.close()
            logger.info("Multi Drive backend stopped.")

    app = FastAPI(
        title="Multi Drive Backend API",
        version="0.4.0",
        description="Backend autentikasi, kepemilikan akun drive, manajemen file terpusat, dan integrasi rclone Multi Drive.",
        lifespan=lifespan,
    )

    @app.exception_handler(RequestValidationError)
    async def validation_exception_handler(
        request: Request, exc: RequestValidationError
    ) -> JSONResponse:
        return JSONResponse(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            content={"detail": _extract_validation_message(exc)},
        )

    @app.exception_handler(Exception)
    async def unhandled_exception_handler(
        request: Request, exc: Exception
    ) -> JSONResponse:
        # Log error type only; never log request body, query params, tokens, or secrets.
        logger.error(
            "Unhandled server error (%s) on %s %s",
            type(exc).__name__,
            request.method,
            request.url.path,
        )
        return JSONResponse(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            content={
                "detail": "Terjadi kesalahan internal pada server. Silakan coba lagi beberapa saat."
            },
        )

    @app.get("/api/v1/health", tags=["Sistem"])
    def health_check(request: Request) -> dict[str, str]:
        with request.app.state.db_pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT 1")
                cur.fetchone()
        return {"status": "ok", "database": "connected"}

    app.include_router(auth.router)
    app.include_router(capacity.router)
    app.include_router(drives.router)
    app.include_router(items.router)
    app.include_router(shares.router)
    app.include_router(activities.router)
    app.include_router(guest_links.router)
    return app


app = create_app()
