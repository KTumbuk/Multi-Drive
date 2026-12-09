"""Centralized Multi Drive File Manager & PostgreSQL `drive_items` Catalog Service.

Security & isolation invariants:
- Every lookup and operation derives `user_id` strictly from the validated
  authenticated session (`AuthenticatedContext`).
- Every `drive_id` is verified against `drive_accounts.user_id = auth.user_id`.
- Every `item_id` is verified via `drive_items JOIN drive_accounts WHERE user_id = auth.user_id`.
- Per-account encrypted credentials are loaded and refreshed strictly for that
  single `drive_id`, never shared across accounts or users.
- Remote names, tokens, and credentials are NEVER returned in API responses.
- Deletion ALWAYS uses Google Drive Trash (`trashed = true`), never silent permanent delete.
"""

from __future__ import annotations

import json
import logging
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path
from uuid import UUID

import psycopg
from fastapi import HTTPException, status

from ..config import DropboxOAuthSettings, GoogleOAuthSettings, OneDriveOAuthSettings
from ..credentials.store import (
    CredentialStoreError,
    ProviderCredentialStore,
    ProviderOAuthCredentials,
    build_credential_ref,
)
from ..db import DatabasePool
from ..providers.google_drive_adapter import (
    GOOGLE_FOLDER_MIME_TYPE,
    CloudDriveProviderAdapter,
    ProviderAdapterError,
    RemoteDownloadStream,
    RemoteDriveCapabilities,
    RemoteDriveItem,
)
from ..providers.google_oauth import GoogleOAuthProvider, GoogleOAuthRevokedError, GoogleProviderError
from ..providers.oauth_base import (
    PROVIDER_DROPBOX,
    PROVIDER_GOOGLE_DRIVE,
    PROVIDER_ONEDRIVE,
    CloudOAuthProvider,
    OAuthProviderError,
    OAuthRevokedError,
    provider_display_name,
)
from ..providers.rclone_runner import IsolatedDriveContext, RcloneError, validate_single_segment_name
from ..schemas import (
    AccountOperationFailureResponse,
    BreadcrumbItemResponse,
    DriveItemCapabilitiesResponse,
    DriveItemResponse,
    DriveQuotaResponse,
    FileListResponse,
)
from .activity_service import ActivityService
from .sharing_service import (
    ItemAccessContext,
    SharingService,
    build_collaborator_capabilities,
)

logger = logging.getLogger("multidrive.files")

_MAX_CONCURRENT_DRIVE_QUERIES = 4
_MAX_ANCESTOR_DEPTH = 64


class FileManagerService:
    """Coordinates centralized file operations, per-account credential isolation, and `drive_items` sync."""

    def __init__(
        self,
        *,
        db_pool: DatabasePool,
        adapter: CloudDriveProviderAdapter,
        credential_store: ProviderCredentialStore,
        google_oauth_provider: GoogleOAuthProvider,
        google_oauth_settings: GoogleOAuthSettings | None,
        sharing_service: SharingService | None = None,
        activity_service: ActivityService | None = None,
        onedrive_oauth_provider: CloudOAuthProvider | None = None,
        dropbox_oauth_provider: CloudOAuthProvider | None = None,
        onedrive_oauth_settings: OneDriveOAuthSettings | None = None,
        dropbox_oauth_settings: DropboxOAuthSettings | None = None,
    ) -> None:
        self._db_pool = db_pool
        self._adapter = adapter
        self._credentials = credential_store
        self._google_oauth = google_oauth_provider
        self._google_settings = google_oauth_settings
        self._onedrive_oauth = onedrive_oauth_provider
        self._dropbox_oauth = dropbox_oauth_provider
        self._onedrive_settings = onedrive_oauth_settings
        self._dropbox_settings = dropbox_oauth_settings
        self._sharing = sharing_service or SharingService()
        self._activity = activity_service or ActivityService()

    # -----------------------------------------------------------------------
    # Public Service Operations
    # -----------------------------------------------------------------------

    def list_items(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None = None,
        parent_item_id: UUID | None = None,
        parent_provider_id: str | None = None,
        shared_with_me: bool = False,
        folders_only: bool = False,
        refresh: bool = True,
        page_tokens_by_drive: dict[str, str] | None = None,
        page_size: int = 50,
    ) -> FileListResponse:
        started = time.perf_counter()
        tokens_map = page_tokens_by_drive or {}

        # If parent_item_id is specified, resolve its authoritative drive_id & provider_item_id.
        resolved_drive_id = drive_id
        resolved_parent_item_id: UUID | None = parent_item_id
        resolved_parent_provider_id: str | None = parent_provider_id

        if parent_item_id is not None:
            parent_row = self._fetch_owned_item_row(conn, user_id=user_id, item_id=parent_item_id)
            if parent_row is None:
                access = self._sharing.authorize_item_access(
                    conn,
                    user_id=user_id,
                    item_id=parent_item_id,
                    required_permission="view",
                )
                parent_item = access.item_row
                if parent_item["tipe_item"] != "folder":
                    raise HTTPException(
                        status_code=status.HTTP_400_BAD_REQUEST,
                        detail="Item yang dibuka bukan folder.",
                    )
                if resolved_drive_id is not None and parent_item["drive_id"] != resolved_drive_id:
                    raise HTTPException(
                        status_code=status.HTTP_400_BAD_REQUEST,
                        detail="Folder induk tidak berada pada akun drive yang dipilih.",
                    )
                owner_drive = self._fetch_drive_row_by_id(
                    conn, drive_id=parent_item["drive_id"]
                )
                if owner_drive is None:
                    raise HTTPException(
                        status_code=status.HTTP_404_NOT_FOUND,
                        detail="Akun drive sumber tidak ditemukan.",
                    )
                items, next_tok, failure = self._list_single_drive_live(
                    conn=conn,
                    drive_row=owner_drive,
                    parent_item_id=parent_item_id,
                    parent_provider_id=parent_item["provider_item_id"],
                    shared_with_me=False,
                    search_query=None,
                    folders_only=folders_only,
                    page_token=tokens_map.get(str(owner_drive["drive_id"])),
                    page_size=page_size,
                )
                scoped_items = [
                    self._apply_collaborator_scope(
                        child,
                        access=access,
                        child_is_descendant=True,
                    )
                    for child in items
                ]
                scoped_items.sort(
                    key=lambda item: (
                        0 if item.tipe_item == "folder" else 1,
                        item.nama_item.lower(),
                        item.account_email.lower(),
                    )
                )
                return FileListResponse(
                    items=scoped_items,
                    next_page_tokens={str(owner_drive["drive_id"]): next_tok}
                    if next_tok
                    else {},
                    account_failures=[failure] if failure is not None else [],
                    elapsed_ms=int((time.perf_counter() - started) * 1000),
                )
            if resolved_drive_id is not None and parent_row["drive_id"] != resolved_drive_id:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Folder induk tidak berada pada akun drive yang dipilih.",
                )
            resolved_drive_id = parent_row["drive_id"]
            resolved_parent_provider_id = parent_row["provider_item_id"]
        elif resolved_parent_provider_id and resolved_parent_provider_id != "root":
            if resolved_drive_id is None:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="drive_id wajib disertakan saat membuka folder tertentu.",
                )
            existing_parent = self._fetch_item_by_provider_id(
                conn, drive_id=resolved_drive_id, provider_item_id=resolved_parent_provider_id
            )
            if existing_parent is not None:
                resolved_parent_item_id = existing_parent["item_id"]

        target_drives = self._fetch_target_drives(conn, user_id=user_id, drive_id=resolved_drive_id)
        if not target_drives:
            return FileListResponse(
                items=[],
                next_page_tokens={},
                account_failures=[],
                elapsed_ms=int((time.perf_counter() - started) * 1000),
            )

        # Optional cached read directly from PostgreSQL `drive_items` when refresh=False.
        if not refresh and not shared_with_me:
            cached = self._list_cached_items(
                conn,
                user_id=user_id,
                drive_ids=[d["drive_id"] for d in target_drives],
                parent_item_id=resolved_parent_item_id,
                folders_only=folders_only,
                limit=page_size * len(target_drives),
            )
            return FileListResponse(
                items=cached,
                next_page_tokens={},
                account_failures=[],
                elapsed_ms=int((time.perf_counter() - started) * 1000),
            )

        # Query single drive directly or multiple drives concurrently with bounded workers.
        all_items: list[DriveItemResponse] = []
        next_tokens: dict[str, str] = {}
        failures: list[AccountOperationFailureResponse] = []

        if not target_drives:
            pass
        elif len(target_drives) == 1:
            d = target_drives[0]
            items, next_tok, failure = self._list_single_drive_live(
                conn=conn,
                drive_row=d,
                parent_item_id=resolved_parent_item_id,
                parent_provider_id=resolved_parent_provider_id,
                shared_with_me=shared_with_me,
                search_query=None,
                folders_only=folders_only,
                page_token=tokens_map.get(str(d["drive_id"])),
                page_size=page_size,
            )
            all_items.extend(items)
            if next_tok:
                next_tokens[str(d["drive_id"])] = next_tok
            if failure is not None:
                failures.append(failure)
        else:
            workers = min(_MAX_CONCURRENT_DRIVE_QUERIES, len(target_drives))
            with ThreadPoolExecutor(max_workers=workers) as executor:
                future_map = {
                    executor.submit(
                        self._list_single_drive_worker,
                        drive_row=d,
                        parent_item_id=resolved_parent_item_id,
                        parent_provider_id=resolved_parent_provider_id,
                        shared_with_me=shared_with_me,
                        search_query=None,
                        folders_only=folders_only,
                        page_token=tokens_map.get(str(d["drive_id"])),
                        page_size=page_size,
                    ): d
                    for d in target_drives
                }
                for future in as_completed(future_map):
                    d = future_map[future]
                    items, next_tok, failure = future.result()
                    all_items.extend(items)
                    if next_tok:
                        next_tokens[str(d["drive_id"])] = next_tok
                    if failure is not None:
                        failures.append(failure)

        all_items.sort(
            key=lambda item: (
                0 if item.tipe_item == "folder" else 1,
                item.nama_item.lower(),
                item.account_email.lower(),
            )
        )
        return FileListResponse(
            items=all_items,
            next_page_tokens=next_tokens,
            account_failures=failures,
            elapsed_ms=int((time.perf_counter() - started) * 1000),
        )

    def search_items(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        query: str,
        drive_id: UUID | None = None,
        page_tokens_by_drive: dict[str, str] | None = None,
        page_size: int = 50,
    ) -> FileListResponse:
        started = time.perf_counter()
        cleaned = (query or "").strip()
        if not cleaned:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Kata kunci pencarian tidak boleh kosong.",
            )
        if len(cleaned) > 200:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Kata kunci pencarian maksimal 200 karakter.",
            )

        tokens_map = page_tokens_by_drive or {}
        target_drives = self._fetch_target_drives(conn, user_id=user_id, drive_id=drive_id)
        if not target_drives and drive_id is not None:
            return FileListResponse(
                items=[],
                next_page_tokens={},
                account_failures=[],
                elapsed_ms=int((time.perf_counter() - started) * 1000),
            )

        all_items: list[DriveItemResponse] = []
        next_tokens: dict[str, str] = {}
        failures: list[AccountOperationFailureResponse] = []

        if not target_drives:
            pass
        elif len(target_drives) == 1:
            d = target_drives[0]
            items, next_tok, failure = self._list_single_drive_live(
                conn=conn,
                drive_row=d,
                parent_item_id=None,
                parent_provider_id=None,
                shared_with_me=False,
                search_query=cleaned,
                folders_only=False,
                page_token=tokens_map.get(str(d["drive_id"])),
                page_size=page_size,
            )
            all_items.extend(items)
            if next_tok:
                next_tokens[str(d["drive_id"])] = next_tok
            if failure is not None:
                failures.append(failure)
        else:
            workers = min(_MAX_CONCURRENT_DRIVE_QUERIES, len(target_drives))
            with ThreadPoolExecutor(max_workers=workers) as executor:
                future_map = {
                    executor.submit(
                        self._list_single_drive_worker,
                        drive_row=d,
                        parent_item_id=None,
                        parent_provider_id=None,
                        shared_with_me=False,
                        search_query=cleaned,
                        folders_only=False,
                        page_token=tokens_map.get(str(d["drive_id"])),
                        page_size=page_size,
                    ): d
                    for d in target_drives
                }
                for future in as_completed(future_map):
                    d = future_map[future]
                    items, next_tok, failure = future.result()
                    all_items.extend(items)
                    if next_tok:
                        next_tokens[str(d["drive_id"])] = next_tok
                    if failure is not None:
                        failures.append(failure)

        if drive_id is None:
            shared_matches = self._search_shared_items_for_user(
                conn,
                user_id=user_id,
                query=cleaned,
                limit=page_size,
            )
            seen_ids = {item.item_id for item in all_items}
            for shared_item in shared_matches:
                if shared_item.item_id not in seen_ids:
                    all_items.append(shared_item)
                    seen_ids.add(shared_item.item_id)

        all_items.sort(
            key=lambda item: (
                0 if item.tipe_item == "folder" else 1,
                item.nama_item.lower(),
                item.account_email.lower(),
            )
        )
        return FileListResponse(
            items=all_items,
            next_page_tokens=next_tokens,
            account_failures=failures,
            elapsed_ms=int((time.perf_counter() - started) * 1000),
        )

    def get_item(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> DriveItemResponse:
        access = self._sharing.authorize_item_access(
            conn, user_id=user_id, item_id=item_id, required_permission="view"
        )
        resp = self._item_row_to_response(access.item_row)
        if not access.is_owner:
            return self._apply_collaborator_scope(
                resp,
                access=access,
                child_is_descendant=access.is_descendant,
            )
        return resp

    def get_breadcrumbs(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> list[BreadcrumbItemResponse]:
        access = self._sharing.authorize_item_access(
            conn, user_id=user_id, item_id=item_id, required_permission="view"
        )
        row = access.item_row
        if not access.is_owner:
            return self._build_collaborator_breadcrumbs(
                conn,
                item_id=item_id,
                shared_root_item_id=access.shared_root_item_id,
            )
        drive_row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=row["drive_id"])
        assert drive_row is not None
        ctx = self._build_drive_context(conn, drive_row=drive_row)

        # Start from the item itself if it is a folder, or from its parent if it is a file.
        if row["tipe_item"] == "folder":
            current_provider_id: str | None = row["provider_item_id"]
        else:
            current_provider_id = row["provider_parent_id"]
            if not current_provider_id:
                try:
                    fresh = self._adapter.get_item(ctx, provider_item_id=row["provider_item_id"])
                    current_provider_id = fresh.primary_parent_provider_id
                except ProviderAdapterError:
                    return []

        reversed_crumbs: list[BreadcrumbItemResponse] = []
        visited: set[str] = set()
        for _ in range(16):
            if not current_provider_id or current_provider_id == "root" or current_provider_id in visited:
                break
            visited.add(current_provider_id)
            try:
                folder = self._adapter.get_item(ctx, provider_item_id=current_provider_id)
            except ProviderAdapterError:
                break
            if not folder.parents and folder.name in ("My Drive", "Drive Saya"):
                break
            upserted = self._upsert_remote_item(
                conn,
                drive_id=drive_row["drive_id"],
                account_email=drive_row["account_email"] or "",
                remote_item=folder,
                explicit_parent_item_id=None,
            )
            conn.commit()
            reversed_crumbs.append(
                BreadcrumbItemResponse(
                    item_id=upserted.item_id,
                    drive_id=upserted.drive_id,
                    account_email=upserted.account_email,
                    provider_item_id=upserted.provider_item_id,
                    nama_item=upserted.nama_item,
                )
            )
            current_provider_id = folder.primary_parent_provider_id

        reversed_crumbs.reverse()
        return reversed_crumbs

    def get_drive_quota(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> DriveQuotaResponse:
        drive_row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if drive_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        try:
            quota = self._adapter.get_quota(ctx)
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE drive_accounts
                SET kapasitas_total = %s,
                    kapasitas_terpakai = %s
                WHERE drive_id = %s AND user_id = %s
                """,
                (quota.kapasitas_total, quota.kapasitas_terpakai, drive_id, user_id),
            )
        conn.commit()

        available = quota.kapasitas_total is not None or quota.kapasitas_terpakai is not None
        free_bytes = quota.free
        if free_bytes is None and quota.kapasitas_total is not None and quota.kapasitas_terpakai is not None:
            free_bytes = max(0, quota.kapasitas_total - quota.kapasitas_terpakai)

        return DriveQuotaResponse(
            drive_id=drive_id,
            account_email=drive_row["account_email"],
            available=available,
            kapasitas_total=quota.kapasitas_total,
            kapasitas_terpakai=quota.kapasitas_terpakai,
            kapasitas_tersedia=free_bytes,
            updated_at=now,
        )

    def create_folder(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None = None,
        name: str,
        parent_item_id: UUID | None = None,
        parent_provider_id: str | None = None,
    ) -> DriveItemResponse:
        try:
            validated_name = validate_single_segment_name(name, item_label="folder")
        except RcloneError as exc:
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        drive_row, resolved_parent_item_id, resolved_parent_provider_id, access = (
            self._resolve_write_target(
                conn,
                user_id=user_id,
                drive_id=drive_id,
                parent_item_id=parent_item_id,
                parent_provider_id=parent_provider_id,
            )
        )
        resolved_drive_id: UUID = drive_row["drive_id"]
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        try:
            if provider == PROVIDER_GOOGLE_DRIVE:
                created = self._adapter.create_folder(
                    ctx,
                    name=validated_name,
                    parent_provider_id=resolved_parent_provider_id,
                )
            else:
                parent_path = self._fetch_item_provider_path(
                    conn, item_id=resolved_parent_item_id
                )
                created = self._adapter.create_folder(
                    ctx,
                    name=validated_name,
                    parent_provider_id=resolved_parent_provider_id,
                    parent_remote_path=parent_path,
                )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        response = self._upsert_remote_item(
            conn,
            drive_id=resolved_drive_id,
            account_email=drive_row["account_email"] or "",
            remote_item=created,
            explicit_parent_item_id=resolved_parent_item_id,
        )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=response.item_id,
            aktivitas="folder_created",
            detail={
                "item_name": response.nama_item,
                "item_type": "folder",
                "account_email": response.account_email,
            },
            commit=False,
        )
        conn.commit()
        if access is not None and not access.is_owner:
            return self._apply_collaborator_scope(
                response, access=access, child_is_descendant=True
            )
        return response

    def upload_file(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None = None,
        local_path: Path,
        filename: str,
        mime_type: str,
        parent_item_id: UUID | None = None,
        parent_provider_id: str | None = None,
    ) -> DriveItemResponse:
        try:
            validated_name = validate_single_segment_name(filename, item_label="file")
        except RcloneError as exc:
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        drive_row, resolved_parent_item_id, resolved_parent_provider_id, access = (
            self._resolve_write_target(
                conn,
                user_id=user_id,
                drive_id=drive_id,
                parent_item_id=parent_item_id,
                parent_provider_id=parent_provider_id,
            )
        )
        resolved_drive_id: UUID = drive_row["drive_id"]
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        try:
            if provider == PROVIDER_GOOGLE_DRIVE:
                uploaded = self._adapter.upload_file(
                    ctx,
                    local_path=local_path,
                    filename=validated_name,
                    mime_type=mime_type or "application/octet-stream",
                    parent_provider_id=resolved_parent_provider_id,
                )
            else:
                parent_path = self._fetch_item_provider_path(
                    conn, item_id=resolved_parent_item_id
                )
                uploaded = self._adapter.upload_file(
                    ctx,
                    local_path=local_path,
                    filename=validated_name,
                    mime_type=mime_type or "application/octet-stream",
                    parent_provider_id=resolved_parent_provider_id,
                    parent_remote_path=parent_path,
                )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        response = self._upsert_remote_item(
            conn,
            drive_id=resolved_drive_id,
            account_email=drive_row["account_email"] or "",
            remote_item=uploaded,
            explicit_parent_item_id=resolved_parent_item_id,
        )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=response.item_id,
            aktivitas="file_uploaded",
            detail={
                "item_name": response.nama_item,
                "item_type": "file",
                "account_email": response.account_email,
            },
            commit=False,
        )
        conn.commit()
        if access is not None and not access.is_owner:
            return self._apply_collaborator_scope(
                response, access=access, child_is_descendant=True
            )
        return response

    def open_download_stream(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        access = self._sharing.authorize_item_access(
            conn, user_id=user_id, item_id=item_id, required_permission="view"
        )
        row = access.item_row
        if row["tipe_item"] == "folder":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Folder tidak dapat diunduh langsung. Buka folder lalu unduh file di dalamnya.",
            )

        drive_row = self._fetch_drive_row_by_id(conn, drive_id=row["drive_id"])
        assert drive_row is not None
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        remote_path = (
            None
            if provider == PROVIDER_GOOGLE_DRIVE
            else (row.get("provider_path") or self._fetch_item_provider_path(conn, item_id=item_id))
        )
        remote_item = RemoteDriveItem(
            provider_item_id=row["provider_item_id"],
            name=row["nama_item"],
            mime_type=row["mime_type"] or "application/octet-stream",
            size_bytes=row["ukuran_file"],
            remote_path=remote_path,
        )
        try:
            stream = self._adapter.open_download_stream(
                ctx,
                item=remote_item,
                export_mime_type=export_mime_type,
            )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        self._activity.record_activity_safe(
            conn,
            user_id=user_id,
            item_id=item_id,
            aktivitas="file_downloaded",
            detail={
                "item_name": row["nama_item"],
                "item_type": row["tipe_item"],
                "account_email": drive_row["account_email"] or "",
            },
            commit=True,
        )
        return stream

    def open_download_stream_for_guest(
        self,
        conn: psycopg.Connection,
        *,
        item_row: dict,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        """Streams an owned file for an already-authorized Guest claim without exposing drive credentials."""
        if item_row["tipe_item"] == "folder":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Folder tidak dapat diunduh langsung.",
            )
        drive_row = self._fetch_drive_row_by_id(conn, drive_id=item_row["drive_id"])
        if drive_row is None or drive_row.get("connection_status") != "connected":
            raise HTTPException(
                status_code=status.HTTP_410_GONE,
                detail="Akun cloud pemilik file sedang tidak terhubung.",
            )
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        remote_path = (
            None
            if provider == PROVIDER_GOOGLE_DRIVE
            else (
                item_row.get("provider_path")
                or self._fetch_item_provider_path(conn, item_id=item_row.get("item_id"))
            )
        )
        remote_item = RemoteDriveItem(
            provider_item_id=item_row["provider_item_id"],
            name=item_row["nama_item"],
            mime_type=item_row.get("mime_type") or "application/octet-stream",
            size_bytes=item_row.get("ukuran_file"),
            remote_path=remote_path,
        )
        try:
            return self._adapter.open_download_stream(
                ctx,
                item=remote_item,
                export_mime_type=export_mime_type,
            )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

    def rename_item(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
        new_name: str,
    ) -> DriveItemResponse:
        access = self._sharing.authorize_item_access(
            conn, user_id=user_id, item_id=item_id, owner_only=True
        )
        row = access.item_row
        try:
            validated_name = validate_single_segment_name(
                new_name, item_label="folder" if row["tipe_item"] == "folder" else "file"
            )
        except RcloneError as exc:
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        if validated_name == row["nama_item"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Nama baru harus berbeda dari nama saat ini.",
            )

        drive_row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=row["drive_id"])
        assert drive_row is not None
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        old_remote_path = (
            None
            if provider == PROVIDER_GOOGLE_DRIVE
            else (row.get("provider_path") or self._fetch_item_provider_path(conn, item_id=item_id))
        )
        try:
            if provider == PROVIDER_GOOGLE_DRIVE:
                updated = self._adapter.rename_item(
                    ctx,
                    provider_item_id=row["provider_item_id"],
                    new_name=validated_name,
                )
            else:
                updated = self._adapter.rename_item(
                    ctx,
                    provider_item_id=row["provider_item_id"],
                    new_name=validated_name,
                    remote_path=old_remote_path,
                    is_folder=(row["tipe_item"] == "folder"),
                )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        if (
            provider != PROVIDER_GOOGLE_DRIVE
            and row["tipe_item"] == "folder"
            and old_remote_path
            and updated.remote_path
            and old_remote_path != updated.remote_path
        ):
            self._update_descendant_provider_paths(
                conn,
                drive_id=row["drive_id"],
                old_prefix=old_remote_path,
                new_prefix=updated.remote_path,
            )

        response = self._upsert_remote_item(
            conn,
            drive_id=row["drive_id"],
            account_email=drive_row["account_email"] or "",
            remote_item=updated,
            explicit_parent_item_id=row["parent_item_id"],
        )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=response.item_id,
            aktivitas="item_renamed",
            detail={
                "old_name": row["nama_item"],
                "new_name": response.nama_item,
                "item_name": response.nama_item,
                "item_type": response.tipe_item,
                "account_email": response.account_email,
            },
            commit=False,
        )
        conn.commit()
        return response

    def move_item(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
        destination_parent_item_id: UUID | None = None,
        destination_parent_provider_id: str | None = None,
    ) -> DriveItemResponse:
        access = self._sharing.authorize_item_access(
            conn, user_id=user_id, item_id=item_id, owner_only=True
        )
        row = access.item_row

        drive_id: UUID = row["drive_id"]
        drive_row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
        assert drive_row is not None

        dest_item_id: UUID | None = None
        dest_provider_id: str = "root"
        if destination_parent_item_id is not None:
            dest_row = self._fetch_owned_item_row(
                conn, user_id=user_id, item_id=destination_parent_item_id
            )
            if dest_row is None:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Folder tujuan tidak ditemukan.",
                )
            if dest_row["drive_id"] != drive_id:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Pemindahan item antar akun Google Drive yang berbeda belum didukung. Pilih folder di akun yang sama.",
                )
            if dest_row["tipe_item"] != "folder":
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Tujuan pemindahan harus berupa folder.",
                )
            dest_item_id = dest_row["item_id"]
            dest_provider_id = dest_row["provider_item_id"]
        elif destination_parent_provider_id and destination_parent_provider_id.strip() not in ("", "root"):
            dest_provider_id = destination_parent_provider_id.strip()
            existing_dest = self._fetch_item_by_provider_id(
                conn, drive_id=drive_id, provider_item_id=dest_provider_id
            )
            if existing_dest is not None:
                dest_item_id = existing_dest["item_id"]

        if row["tipe_item"] == "folder" and (
            dest_provider_id == row["provider_item_id"] or dest_item_id == row["item_id"]
        ):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Folder tidak dapat dipindahkan ke dalam dirinya sendiri.",
            )

        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        old_remote_path = (
            None
            if provider == PROVIDER_GOOGLE_DRIVE
            else (row.get("provider_path") or self._fetch_item_provider_path(conn, item_id=item_id))
        )
        dest_remote_path = (
            None
            if provider == PROVIDER_GOOGLE_DRIVE
            else (
                ""
                if dest_provider_id == "root"
                else self._fetch_item_provider_path(conn, item_id=dest_item_id)
            )
        )
        try:
            if provider == PROVIDER_GOOGLE_DRIVE:
                live_item = self._adapter.get_item(ctx, provider_item_id=row["provider_item_id"])
            else:
                live_item = self._adapter.get_item(
                    ctx,
                    provider_item_id=row["provider_item_id"],
                    remote_path=old_remote_path,
                )
            if len(live_item.parents) == 1 and live_item.parents[0] == dest_provider_id:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Item sudah berada di folder tujuan yang dipilih.",
                )
            if row["tipe_item"] == "folder" and dest_provider_id != "root":
                if provider == PROVIDER_GOOGLE_DRIVE:
                    self._ensure_not_descendant(
                        ctx,
                        moving_folder_provider_id=row["provider_item_id"],
                        candidate_dest_provider_id=dest_provider_id,
                    )
                elif (
                    old_remote_path
                    and dest_remote_path
                    and (
                        dest_remote_path == old_remote_path
                        or dest_remote_path.startswith(f"{old_remote_path}/")
                    )
                ):
                    raise HTTPException(
                        status_code=status.HTTP_400_BAD_REQUEST,
                        detail="Folder tidak dapat dipindahkan ke dalam subfoldernya sendiri.",
                    )
            if provider == PROVIDER_GOOGLE_DRIVE:
                moved = self._adapter.move_item(
                    ctx,
                    provider_item_id=row["provider_item_id"],
                    new_parent_provider_id=dest_provider_id,
                    previous_parent_ids=live_item.parents,
                )
            else:
                moved = self._adapter.move_item(
                    ctx,
                    provider_item_id=row["provider_item_id"],
                    new_parent_provider_id=dest_provider_id,
                    previous_parent_ids=live_item.parents,
                    remote_path=old_remote_path,
                    new_parent_remote_path=dest_remote_path,
                    is_folder=(row["tipe_item"] == "folder"),
                )
        except HTTPException:
            raise
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        if (
            provider != PROVIDER_GOOGLE_DRIVE
            and row["tipe_item"] == "folder"
            and old_remote_path
            and moved.remote_path
            and old_remote_path != moved.remote_path
        ):
            self._update_descendant_provider_paths(
                conn,
                drive_id=drive_id,
                old_prefix=old_remote_path,
                new_prefix=moved.remote_path,
            )

        response = self._upsert_remote_item(
            conn,
            drive_id=drive_id,
            account_email=drive_row["account_email"] or "",
            remote_item=moved,
            explicit_parent_item_id=dest_item_id if dest_provider_id != "root" else None,
            force_null_parent=(dest_provider_id == "root"),
        )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=response.item_id,
            aktivitas="item_moved",
            detail={
                "item_name": response.nama_item,
                "item_type": response.tipe_item,
                "account_email": response.account_email,
                "destination": "Root Drive" if dest_provider_id == "root" else dest_provider_id,
            },
            commit=False,
        )
        conn.commit()
        return response

    def trash_item(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> str:
        access = self._sharing.authorize_item_access(
            conn,
            user_id=user_id,
            item_id=item_id,
            required_permission="delete",
            allow_delete_root=False,
        )
        row = access.item_row
        drive_row = self._fetch_drive_row_by_id(conn, drive_id=row["drive_id"])
        assert drive_row is not None
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        remote_path = (
            None
            if provider == PROVIDER_GOOGLE_DRIVE
            else (row.get("provider_path") or self._fetch_item_provider_path(conn, item_id=item_id))
        )
        try:
            if provider == PROVIDER_GOOGLE_DRIVE:
                self._adapter.move_to_trash(ctx, provider_item_id=row["provider_item_id"])
            else:
                self._adapter.move_to_trash(
                    ctx,
                    provider_item_id=row["provider_item_id"],
                    remote_path=remote_path,
                    is_folder=(row["tipe_item"] == "folder"),
                )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO drive_item_metadata (item_id, is_trashed, last_synced_at)
                VALUES (%s, TRUE, %s)
                ON CONFLICT (item_id) DO UPDATE SET
                    is_trashed = TRUE,
                    last_synced_at = EXCLUDED.last_synced_at
                """,
                (item_id, now),
            )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=item_id,
            aktivitas="item_trashed",
            detail={
                "item_name": row["nama_item"],
                "item_type": row["tipe_item"],
                "account_email": drive_row["account_email"] or "",
            },
            commit=False,
        )
        conn.commit()
        kind = "Folder" if row["tipe_item"] == "folder" else "File"
        return f'{kind} "{row["nama_item"]}" berhasil dipindahkan ke Sampah Google Drive.'

    def list_trashed_items(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None = None,
        search_query: str | None = None,
        page_tokens_by_drive: dict[str, str] | None = None,
        page_size: int = 50,
    ) -> FileListResponse:
        started = time.perf_counter()
        tokens_map = page_tokens_by_drive or {}
        cleaned_search = (search_query or "").strip() or None

        target_drives = self._fetch_target_drives(conn, user_id=user_id, drive_id=drive_id)
        if not target_drives:
            return FileListResponse(
                items=[],
                next_page_tokens={},
                account_failures=[],
                elapsed_ms=int((time.perf_counter() - started) * 1000),
            )

        supported_drives: list[dict] = []
        unsupported_drives: list[dict] = []
        for d in target_drives:
            provider = d.get("provider") or PROVIDER_GOOGLE_DRIVE
            if provider == PROVIDER_GOOGLE_DRIVE:
                supported_drives.append(d)
            else:
                unsupported_drives.append(d)

        all_items: list[DriveItemResponse] = []
        next_tokens: dict[str, str] = {}
        failures: list[AccountOperationFailureResponse] = []

        if drive_id is not None or (not supported_drives and unsupported_drives):
            for d in unsupported_drives:
                failures.append(
                    AccountOperationFailureResponse(
                        drive_id=d["drive_id"],
                        account_email=d["account_email"] or str(d["drive_id"]),
                        message=(
                            "Pengelolaan Sampah langsung saat ini baru didukung untuk akun "
                            "Google Drive. Kelola item terhapus langsung melalui portal web provider."
                        ),
                        requires_reauth=False,
                    )
                )

        if len(supported_drives) == 1:
            d = supported_drives[0]
            items, next_tok, failure = self._list_single_drive_trash_live(
                conn=conn,
                drive_row=d,
                search_query=cleaned_search,
                page_token=tokens_map.get(str(d["drive_id"])),
                page_size=page_size,
            )
            all_items.extend(items)
            if next_tok:
                next_tokens[str(d["drive_id"])] = next_tok
            if failure is not None:
                failures.append(failure)
        elif len(supported_drives) > 1:
            workers = min(_MAX_CONCURRENT_DRIVE_QUERIES, len(supported_drives))
            with ThreadPoolExecutor(max_workers=workers) as executor:
                future_map = {
                    executor.submit(
                        self._list_single_drive_trash_worker,
                        drive_row=d,
                        search_query=cleaned_search,
                        page_token=tokens_map.get(str(d["drive_id"])),
                        page_size=page_size,
                    ): d
                    for d in supported_drives
                }
                for future in as_completed(future_map):
                    d = future_map[future]
                    items, next_tok, failure = future.result()
                    all_items.extend(items)
                    if next_tok:
                        next_tokens[str(d["drive_id"])] = next_tok
                    if failure is not None:
                        failures.append(failure)

        min_dt = datetime.min.replace(tzinfo=timezone.utc)
        all_items.sort(
            key=lambda item: (
                0 if item.tipe_item == "folder" else 1,
                -((item.trashed_at or item.updated_at or min_dt).timestamp()),
                item.nama_item.lower(),
            )
        )
        return FileListResponse(
            items=all_items,
            next_page_tokens=next_tokens,
            account_failures=failures,
            elapsed_ms=int((time.perf_counter() - started) * 1000),
        )

    def restore_trashed_item(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> DriveItemResponse:
        row = self._fetch_owned_trashed_item_row(conn, user_id=user_id, item_id=item_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Item di Sampah tidak ditemukan atau Anda tidak memiliki akses.",
            )
        drive_row = self._fetch_drive_row_by_id(conn, drive_id=row["drive_id"])
        assert drive_row is not None
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        if provider != PROVIDER_GOOGLE_DRIVE:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Pemulihan item dari Sampah saat ini baru didukung untuk Google Drive.",
            )
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        try:
            restored = self._adapter.restore_from_trash(
                ctx,
                provider_item_id=row["provider_item_id"],
            )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        response = self._upsert_remote_item(
            conn,
            drive_id=row["drive_id"],
            account_email=drive_row["account_email"] or str(row["drive_id"]),
            remote_item=restored,
            explicit_parent_item_id=None,
            force_null_parent=False,
        )
        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=item_id,
            aktivitas="item_restored",
            detail={
                "item_name": restored.name,
                "item_type": restored.normalized_type,
                "account_email": drive_row["account_email"] or "",
            },
            commit=False,
        )
        conn.commit()
        return response

    def delete_item_permanently(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> str:
        row = self._fetch_owned_trashed_item_row(conn, user_id=user_id, item_id=item_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Item di Sampah tidak ditemukan atau Anda tidak memiliki akses.",
            )
        drive_row = self._fetch_drive_row_by_id(conn, drive_id=row["drive_id"])
        assert drive_row is not None
        provider = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        if provider != PROVIDER_GOOGLE_DRIVE:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Penghapusan permanen dari Sampah saat ini baru didukung untuk Google Drive.",
            )
        ctx = self._build_drive_context(conn, drive_row=drive_row)
        try:
            self._adapter.delete_permanently(
                ctx,
                provider_item_id=row["provider_item_id"],
            )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        self._activity.record_activity(
            conn,
            user_id=user_id,
            item_id=None,
            aktivitas="item_deleted_permanently",
            detail={
                "item_name": row["nama_item"],
                "item_type": row["tipe_item"],
                "account_email": drive_row["account_email"] or "",
            },
            commit=False,
        )
        with conn.cursor() as cur:
            cur.execute("DELETE FROM drive_items WHERE item_id = %s", (item_id,))
        conn.commit()
        kind = "Folder" if row["tipe_item"] == "folder" else "File"
        return f'{kind} "{row["nama_item"]}" berhasil dihapus secara permanen.'

    def empty_trash(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None = None,
    ) -> str:
        target_drives = self._fetch_target_drives(conn, user_id=user_id, drive_id=drive_id)
        if not target_drives:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Tidak ada akun Google Drive terhubung untuk dikosongkan sampahnya.",
            )
        google_drives = [
            d for d in target_drives
            if (d.get("provider") or PROVIDER_GOOGLE_DRIVE) == PROVIDER_GOOGLE_DRIVE
        ]
        if drive_id is not None and not google_drives:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Kosongkan Sampah langsung saat ini baru didukung untuk akun Google Drive.",
            )
        if not google_drives:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Tidak ada akun Google Drive terhubung untuk dikosongkan sampahnya.",
            )

        succeeded_emails: list[str] = []
        failed_messages: list[str] = []

        for d in google_drives:
            account_email = d["account_email"] or str(d["drive_id"])
            try:
                ctx = self._build_drive_context(conn, drive_row=d)
                self._adapter.empty_trash(ctx)
            except ProviderAdapterError as exc:
                self._handle_provider_failure(conn, drive_row=d, error=exc)
                if len(google_drives) == 1:
                    raise HTTPException(status_code=exc.status_code, detail=exc.message) from None
                failed_messages.append(f"{account_email}: {exc.message}")
                continue
            except HTTPException as exc:
                if len(google_drives) == 1:
                    raise
                failed_messages.append(f"{account_email}: {exc.detail}")
                continue

            with conn.cursor() as cur:
                cur.execute(
                    """
                    DELETE FROM drive_items
                    WHERE drive_id = %s
                      AND item_id IN (
                          SELECT item_id FROM drive_item_metadata WHERE is_trashed = TRUE
                      )
                    """,
                    (d["drive_id"],),
                )
            self._activity.record_activity(
                conn,
                user_id=user_id,
                item_id=None,
                aktivitas="trash_emptied",
                detail={"account_email": account_email},
                commit=False,
            )
            conn.commit()
            succeeded_emails.append(account_email)

        if not succeeded_emails and failed_messages:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Gagal mengosongkan Sampah: " + "; ".join(failed_messages),
            )
        if failed_messages:
            return (
                f"Sampah dikosongkan untuk {len(succeeded_emails)} akun, "
                f"namun gagal pada {len(failed_messages)} akun."
            )
        if len(succeeded_emails) == 1:
            return f"Sampah Google Drive ({succeeded_emails[0]}) berhasil dikosongkan."
        return f"Sampah pada {len(succeeded_emails)} akun Google Drive berhasil dikosongkan."

    # -----------------------------------------------------------------------
    # Internal Helpers: Multi-Drive Sync, Credential Isolation & DB Upsert
    # -----------------------------------------------------------------------

    def _list_single_drive_worker(
        self,
        *,
        drive_row: dict,
        parent_item_id: UUID | None,
        parent_provider_id: str | None,
        shared_with_me: bool,
        search_query: str | None,
        folders_only: bool,
        page_token: str | None,
        page_size: int,
    ) -> tuple[list[DriveItemResponse], str | None, AccountOperationFailureResponse | None]:
        with self._db_pool.connection() as conn:
            return self._list_single_drive_live(
                conn=conn,
                drive_row=drive_row,
                parent_item_id=parent_item_id,
                parent_provider_id=parent_provider_id,
                shared_with_me=shared_with_me,
                search_query=search_query,
                folders_only=folders_only,
                page_token=page_token,
                page_size=page_size,
            )

    def _list_single_drive_trash_worker(
        self,
        *,
        drive_row: dict,
        search_query: str | None,
        page_token: str | None,
        page_size: int,
    ) -> tuple[list[DriveItemResponse], str | None, AccountOperationFailureResponse | None]:
        with self._db_pool.connection() as conn:
            return self._list_single_drive_trash_live(
                conn=conn,
                drive_row=drive_row,
                search_query=search_query,
                page_token=page_token,
                page_size=page_size,
            )

    def _list_single_drive_trash_live(
        self,
        *,
        conn: psycopg.Connection,
        drive_row: dict,
        search_query: str | None,
        page_token: str | None,
        page_size: int,
    ) -> tuple[list[DriveItemResponse], str | None, AccountOperationFailureResponse | None]:
        drive_id: UUID = drive_row["drive_id"]
        account_email: str = drive_row["account_email"] or str(drive_id)
        try:
            ctx = self._build_drive_context(conn, drive_row=drive_row)
            page = self._adapter.list_trashed_items(
                ctx,
                search_query=search_query,
                page_token=page_token,
                page_size=page_size,
            )
        except HTTPException as exc:
            return (
                [],
                None,
                AccountOperationFailureResponse(
                    drive_id=drive_id,
                    account_email=account_email,
                    message=str(exc.detail),
                    requires_reauth=(exc.status_code == 401),
                ),
            )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            return (
                [],
                None,
                AccountOperationFailureResponse(
                    drive_id=drive_id,
                    account_email=account_email,
                    message=exc.message,
                    requires_reauth=exc.requires_reauth,
                ),
            )

        responses: list[DriveItemResponse] = []
        for remote in page.items:
            resp = self._upsert_remote_item(
                conn,
                drive_id=drive_id,
                account_email=account_email,
                remote_item=remote,
                explicit_parent_item_id=None,
                force_null_parent=False,
            )
            responses.append(resp)

        conn.commit()
        return responses, page.next_page_token, None

    def _list_single_drive_live(
        self,
        *,
        conn: psycopg.Connection,
        drive_row: dict,
        parent_item_id: UUID | None,
        parent_provider_id: str | None,
        shared_with_me: bool,
        search_query: str | None,
        folders_only: bool,
        page_token: str | None,
        page_size: int,
    ) -> tuple[list[DriveItemResponse], str | None, AccountOperationFailureResponse | None]:
        drive_id: UUID = drive_row["drive_id"]
        provider: str = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        account_email: str = drive_row["account_email"] or str(drive_id)
        try:
            ctx = self._build_drive_context(conn, drive_row=drive_row)
            if provider == PROVIDER_GOOGLE_DRIVE:
                page = self._adapter.list_items(
                    ctx,
                    folder_provider_id=parent_provider_id,
                    shared_with_me=shared_with_me,
                    search_query=search_query,
                    folders_only=folders_only,
                    page_token=page_token,
                    page_size=page_size,
                )
            else:
                parent_path = self._fetch_item_provider_path(
                    conn, item_id=parent_item_id
                )
                page = self._adapter.list_items(
                    ctx,
                    folder_provider_id=parent_provider_id,
                    parent_remote_path=parent_path,
                    shared_with_me=shared_with_me,
                    search_query=search_query,
                    folders_only=folders_only,
                    page_token=page_token,
                    page_size=page_size,
                )
        except HTTPException as exc:
            return (
                [],
                None,
                AccountOperationFailureResponse(
                    drive_id=drive_id,
                    account_email=account_email,
                    message=str(exc.detail),
                    requires_reauth=(exc.status_code == 401),
                ),
            )
        except ProviderAdapterError as exc:
            self._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            return (
                [],
                None,
                AccountOperationFailureResponse(
                    drive_id=drive_id,
                    account_email=account_email,
                    message=exc.message,
                    requires_reauth=exc.requires_reauth,
                ),
            )

        is_root_listing = (
            not shared_with_me
            and not search_query
            and parent_item_id is None
            and (not parent_provider_id or parent_provider_id == "root")
        )
        responses: list[DriveItemResponse] = []
        seen_provider_ids: list[str] = []
        for remote in page.items:
            if remote.trashed:
                continue
            seen_provider_ids.append(remote.provider_item_id)
            resp = self._upsert_remote_item(
                conn,
                drive_id=drive_id,
                account_email=account_email,
                remote_item=remote,
                explicit_parent_item_id=parent_item_id,
                force_null_parent=is_root_listing,
            )
            responses.append(resp)

        # Reconcile remotely deleted/trashed items when we received a complete folder snapshot.
        if (
            not shared_with_me
            and not search_query
            and not folders_only
            and not page_token
            and not page.next_page_token
        ):
            self._reconcile_missing_children(
                conn,
                drive_id=drive_id,
                parent_item_id=parent_item_id,
                is_root=is_root_listing,
                active_provider_ids=seen_provider_ids,
            )

        conn.commit()
        return responses, page.next_page_token, None

    def _build_drive_context(
        self,
        conn: psycopg.Connection,
        *,
        drive_row: dict,
    ) -> IsolatedDriveContext:
        """Loads and refreshes encrypted server-side credentials strictly for ONE `drive_id`."""
        drive_id: UUID = drive_row["drive_id"]
        provider: str = drive_row.get("provider") or PROVIDER_GOOGLE_DRIVE
        label = provider_display_name(provider)
        credential_ref = drive_row["credential_ref"] or build_credential_ref(
            provider, drive_id
        )
        try:
            creds = self._credentials.load(credential_ref)
        except CredentialStoreError:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Kredensial terenkripsi akun drive tidak dapat dibaca. Silakan otorisasi ulang.",
            ) from None

        if creds is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail=f"Kredensial {label} untuk akun ini belum tersedia. Silakan otorisasi ulang.",
            )

        active_creds = creds
        if active_creds.is_expired():
            if not active_creds.has_refresh_token:
                self._mark_drive_needs_auth(
                    conn,
                    drive_id=drive_id,
                    credential_ref=credential_ref,
                    message="Token akses telah kedaluwarsa dan tidak memiliki refresh token. Silakan otorisasi ulang.",
                )
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED,
                    detail=f"Token akses {label} kedaluwarsa. Silakan lakukan otorisasi ulang.",
                )
            try:
                if provider == PROVIDER_GOOGLE_DRIVE:
                    refreshed = self._google_oauth.refresh_access_token(
                        refresh_token=active_creds.refresh_token or "",
                        previous_scopes=active_creds.scopes,
                    )
                elif provider == PROVIDER_ONEDRIVE and self._onedrive_oauth is not None:
                    refreshed = self._onedrive_oauth.refresh_access_token(
                        refresh_token=active_creds.refresh_token or "",
                        previous_scopes=active_creds.scopes,
                    )
                elif provider == PROVIDER_DROPBOX and self._dropbox_oauth is not None:
                    refreshed = self._dropbox_oauth.refresh_access_token(
                        refresh_token=active_creds.refresh_token or "",
                        previous_scopes=active_creds.scopes,
                    )
                else:
                    raise HTTPException(
                        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                        detail=f"Konfigurasi OAuth {label} belum tersedia untuk memperbarui token.",
                    )
                active_creds = ProviderOAuthCredentials(
                    provider=active_creds.provider,
                    remote_account_id=active_creds.remote_account_id,
                    access_token=refreshed.access_token,
                    refresh_token=refreshed.refresh_token or active_creds.refresh_token,
                    expires_at=refreshed.expires_at,
                    token_type=refreshed.token_type,
                    scopes=refreshed.scopes,
                    updated_at=datetime.now(timezone.utc),
                    provider_metadata=active_creds.provider_metadata,
                )
                self._credentials.save(credential_ref, active_creds)
            except (GoogleOAuthRevokedError, OAuthRevokedError) as exc:
                self._mark_drive_needs_auth(
                    conn,
                    drive_id=drive_id,
                    credential_ref=credential_ref,
                    message=exc.message,
                )
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED, detail=exc.message
                ) from None
            except (GoogleProviderError, OAuthProviderError) as exc:
                raise HTTPException(status_code=exc.status_code, detail=exc.message) from None

        meta: dict[str, str] = {}
        raw_meta = drive_row.get("provider_metadata_json")
        if isinstance(raw_meta, str) and raw_meta.strip():
            try:
                decoded = json.loads(raw_meta)
                if isinstance(decoded, dict):
                    meta = {str(k): str(v) for k, v in decoded.items() if v is not None}
            except json.JSONDecodeError:
                pass
        meta.update(active_creds.provider_metadata)

        oauth_cfg = self._google_settings or GoogleOAuthSettings(
            client_id="", client_secret=""
        )
        client_id = ""
        client_secret = ""
        if provider == PROVIDER_GOOGLE_DRIVE:
            client_id = oauth_cfg.client_id
            client_secret = oauth_cfg.client_secret
        elif provider == PROVIDER_ONEDRIVE and self._onedrive_settings is not None:
            client_id = self._onedrive_settings.client_id
            client_secret = self._onedrive_settings.client_secret
        elif provider == PROVIDER_DROPBOX and self._dropbox_settings is not None:
            client_id = self._dropbox_settings.client_id
            client_secret = self._dropbox_settings.client_secret

        return IsolatedDriveContext(
            drive_id=drive_id,
            account_email=drive_row["account_email"] or str(drive_id),
            credentials=active_creds,
            google_oauth=oauth_cfg,
            provider=provider,
            client_id=client_id,
            client_secret=client_secret,
            provider_metadata=meta,
        )

    def _upsert_remote_item(
        self,
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
        account_email: str,
        remote_item: RemoteDriveItem,
        explicit_parent_item_id: UUID | None,
        force_null_parent: bool = False,
    ) -> DriveItemResponse:
        resolved_parent_item_id: UUID | None
        if force_null_parent:
            resolved_parent_item_id = None
        elif explicit_parent_item_id is not None:
            resolved_parent_item_id = explicit_parent_item_id
        elif remote_item.primary_parent_provider_id:
            parent_row = self._fetch_item_by_provider_id(
                conn,
                drive_id=drive_id,
                provider_item_id=remote_item.primary_parent_provider_id,
            )
            resolved_parent_item_id = parent_row["item_id"] if parent_row else None
        else:
            resolved_parent_item_id = None

        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO drive_items (
                    drive_id,
                    parent_item_id,
                    provider_item_id,
                    nama_item,
                    tipe_item,
                    ukuran_file,
                    is_private,
                    created_at,
                    updated_at
                )
                VALUES (%s, %s, %s, %s, %s, %s, TRUE, %s, %s)
                ON CONFLICT (drive_id, provider_item_id)
                DO UPDATE SET
                    parent_item_id = CASE
                        WHEN %s THEN NULL
                        ELSE COALESCE(EXCLUDED.parent_item_id, drive_items.parent_item_id)
                    END,
                    nama_item = EXCLUDED.nama_item,
                    tipe_item = EXCLUDED.tipe_item,
                    ukuran_file = EXCLUDED.ukuran_file,
                    updated_at = COALESCE(EXCLUDED.updated_at, drive_items.updated_at, NOW())
                RETURNING
                    item_id,
                    drive_id,
                    parent_item_id,
                    provider_item_id,
                    nama_item,
                    tipe_item,
                    ukuran_file,
                    is_private,
                    created_at,
                    updated_at
                """,
                (
                    drive_id,
                    resolved_parent_item_id,
                    remote_item.provider_item_id,
                    remote_item.name,
                    remote_item.normalized_type,
                    remote_item.size_bytes,
                    remote_item.created_at or now,
                    remote_item.updated_at or now,
                    force_null_parent,
                ),
            )
            item_row = cur.fetchone()
            assert item_row is not None

            caps = remote_item.capabilities
            cur.execute(
                """
                INSERT INTO drive_item_metadata (
                    item_id,
                    mime_type,
                    provider_parent_id,
                    is_shared_with_me,
                    owned_by_me,
                    can_rename,
                    can_move,
                    can_trash,
                    can_download,
                    can_add_children,
                    web_view_link,
                    is_trashed,
                    last_synced_at,
                    provider_path
                )
                VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                ON CONFLICT (item_id)
                DO UPDATE SET
                    mime_type = EXCLUDED.mime_type,
                    provider_parent_id = EXCLUDED.provider_parent_id,
                    is_shared_with_me = EXCLUDED.is_shared_with_me,
                    owned_by_me = EXCLUDED.owned_by_me,
                    can_rename = EXCLUDED.can_rename,
                    can_move = EXCLUDED.can_move,
                    can_trash = EXCLUDED.can_trash,
                    can_download = EXCLUDED.can_download,
                    can_add_children = EXCLUDED.can_add_children,
                    web_view_link = EXCLUDED.web_view_link,
                    is_trashed = EXCLUDED.is_trashed,
                    last_synced_at = EXCLUDED.last_synced_at,
                    provider_path = COALESCE(EXCLUDED.provider_path, drive_item_metadata.provider_path)
                """,
                (
                    item_row["item_id"],
                    remote_item.mime_type,
                    remote_item.primary_parent_provider_id,
                    remote_item.shared and not remote_item.owned_by_me,
                    remote_item.owned_by_me,
                    caps.can_rename,
                    caps.can_move_item_within_drive,
                    caps.can_trash,
                    caps.can_download,
                    caps.can_add_children,
                    remote_item.web_view_link,
                    remote_item.trashed,
                    now,
                    remote_item.remote_path,
                ),
            )

        return DriveItemResponse(
            item_id=item_row["item_id"],
            drive_id=drive_id,
            provider=self._fetch_drive_provider(conn, drive_id=drive_id),
            account_email=account_email,
            parent_item_id=item_row["parent_item_id"],
            provider_item_id=item_row["provider_item_id"],
            nama_item=item_row["nama_item"],
            tipe_item=item_row["tipe_item"],
            mime_type=remote_item.mime_type,
            ukuran_file=item_row["ukuran_file"],
            is_private=item_row["is_private"],
            created_at=item_row["created_at"],
            updated_at=item_row["updated_at"],
            parents=list(remote_item.parents),
            shared=remote_item.shared,
            owned_by_me=remote_item.owned_by_me,
            trashed=remote_item.trashed,
            trashed_at=remote_item.trashed_at,
            web_view_link=remote_item.web_view_link,
            capabilities=DriveItemCapabilitiesResponse(
                can_edit=caps.can_edit,
                can_rename=caps.can_rename,
                can_delete=caps.can_delete,
                can_trash=caps.can_trash,
                can_move_item_within_drive=caps.can_move_item_within_drive,
                can_add_children=caps.can_add_children,
                can_download=caps.can_download,
            ),
        )

    def _reconcile_missing_children(
        self,
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
        parent_item_id: UUID | None,
        is_root: bool,
        active_provider_ids: list[str],
    ) -> None:
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            if is_root:
                cur.execute(
                    """
                    UPDATE drive_item_metadata m
                    SET is_trashed = TRUE, last_synced_at = %s
                    FROM drive_items i
                    WHERE m.item_id = i.item_id
                      AND i.drive_id = %s
                      AND i.parent_item_id IS NULL
                      AND m.is_shared_with_me = FALSE
                      AND m.is_trashed = FALSE
                      AND NOT (i.provider_item_id = ANY(%s))
                    """,
                    (now, drive_id, active_provider_ids),
                )
            elif parent_item_id is not None:
                cur.execute(
                    """
                    UPDATE drive_item_metadata m
                    SET is_trashed = TRUE, last_synced_at = %s
                    FROM drive_items i
                    WHERE m.item_id = i.item_id
                      AND i.drive_id = %s
                      AND i.parent_item_id = %s
                      AND m.is_trashed = FALSE
                      AND NOT (i.provider_item_id = ANY(%s))
                    """,
                    (now, drive_id, parent_item_id, active_provider_ids),
                )

    def _ensure_not_descendant(
        self,
        ctx: IsolatedDriveContext,
        *,
        moving_folder_provider_id: str,
        candidate_dest_provider_id: str,
    ) -> None:
        visited: set[str] = set()
        current_id: str | None = candidate_dest_provider_id
        for _ in range(_MAX_ANCESTOR_DEPTH):
            if not current_id or current_id == "root":
                break
            if current_id == moving_folder_provider_id:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Folder tidak dapat dipindahkan ke dalam subfoldernya sendiri.",
                )
            if current_id in visited:
                break
            visited.add(current_id)
            parent_meta = self._adapter.get_item(ctx, provider_item_id=current_id)
            if moving_folder_provider_id in parent_meta.parents:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Folder tidak dapat dipindahkan ke dalam subfoldernya sendiri.",
                )
            current_id = parent_meta.primary_parent_provider_id

    def _resolve_parent_in_drive(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
        parent_item_id: UUID | None,
        parent_provider_id: str | None,
    ) -> tuple[UUID | None, str | None]:
        if parent_item_id is not None:
            parent_row = self._fetch_owned_item_row(conn, user_id=user_id, item_id=parent_item_id)
            if parent_row is None or parent_row["drive_id"] != drive_id:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Folder tujuan tidak ditemukan pada akun drive yang dipilih.",
                )
            if parent_row["tipe_item"] != "folder":
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Tujuan harus berupa folder.",
                )
            return parent_row["item_id"], parent_row["provider_item_id"]

        if parent_provider_id and parent_provider_id.strip() not in ("", "root"):
            cleaned = parent_provider_id.strip()
            existing = self._fetch_item_by_provider_id(
                conn, drive_id=drive_id, provider_item_id=cleaned
            )
            return (existing["item_id"] if existing else None), cleaned

        return None, None

    def _fetch_target_drives(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None,
    ) -> list[dict]:
        if drive_id is not None:
            row = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
            if row is None:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Akun drive tidak ditemukan.",
                )
            return [row]

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    d.drive_id,
                    d.user_id,
                    d.provider,
                    d.account_email,
                    d.remote_account_id,
                    s.credential_ref,
                    s.provider_metadata_json,
                    COALESCE(s.connection_status, 'connected') AS connection_status
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.user_id = %s
                ORDER BY d.connected_at ASC, d.drive_id ASC
                """,
                (user_id,),
            )
            return list(cur.fetchall())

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
                    s.credential_ref,
                    s.provider_metadata_json,
                    COALESCE(s.connection_status, 'connected') AS connection_status
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.drive_id = %s AND d.user_id = %s
                """,
                (drive_id, user_id),
            )
            return cur.fetchone()

    def _fetch_owned_item_row(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    i.item_id,
                    i.drive_id,
                    i.parent_item_id,
                    i.provider_item_id,
                    i.nama_item,
                    i.tipe_item,
                    i.ukuran_file,
                    i.is_private,
                    i.created_at,
                    i.updated_at,
                    d.provider,
                    d.account_email,
                    m.mime_type,
                    m.provider_parent_id,
                    m.provider_path,
                    m.is_shared_with_me,
                    m.owned_by_me,
                    m.can_rename,
                    m.can_move,
                    m.can_trash,
                    m.can_download,
                    m.can_add_children,
                    m.web_view_link,
                    COALESCE(m.is_trashed, FALSE) AS is_trashed
                FROM drive_items i
                JOIN drive_accounts d ON d.drive_id = i.drive_id
                LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                WHERE i.item_id = %s
                  AND d.user_id = %s
                  AND COALESCE(m.is_trashed, FALSE) = FALSE
                """,
                (item_id, user_id),
            )
            return cur.fetchone()

    def _fetch_owned_trashed_item_row(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    i.item_id,
                    i.drive_id,
                    i.parent_item_id,
                    i.provider_item_id,
                    i.nama_item,
                    i.tipe_item,
                    i.ukuran_file,
                    i.is_private,
                    i.created_at,
                    i.updated_at,
                    d.provider,
                    d.account_email,
                    m.mime_type,
                    m.provider_parent_id,
                    m.provider_path,
                    m.is_shared_with_me,
                    m.owned_by_me,
                    m.can_rename,
                    m.can_move,
                    m.can_trash,
                    m.can_download,
                    m.can_add_children,
                    m.web_view_link,
                    COALESCE(m.is_trashed, FALSE) AS is_trashed
                FROM drive_items i
                JOIN drive_accounts d ON d.drive_id = i.drive_id
                LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                WHERE i.item_id = %s
                  AND d.user_id = %s
                  AND COALESCE(m.is_trashed, FALSE) = TRUE
                """,
                (item_id, user_id),
            )
            return cur.fetchone()

    def _fetch_item_by_provider_id(
        self,
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
        provider_item_id: str,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT item_id, drive_id, parent_item_id, provider_item_id, nama_item, tipe_item
                FROM drive_items
                WHERE drive_id = %s AND provider_item_id = %s
                """,
                (drive_id, provider_item_id),
            )
            return cur.fetchone()

    def _list_cached_items(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_ids: list[UUID],
        parent_item_id: UUID | None,
        folders_only: bool,
        limit: int,
    ) -> list[DriveItemResponse]:
        with conn.cursor() as cur:
            if parent_item_id is None:
                cur.execute(
                    """
                    SELECT
                        i.item_id, i.drive_id, i.parent_item_id, i.provider_item_id,
                        i.nama_item, i.tipe_item, i.ukuran_file, i.is_private,
                        i.created_at, i.updated_at, d.provider, d.account_email,
                        m.mime_type, m.provider_parent_id, m.is_shared_with_me,
                        m.owned_by_me, m.can_rename, m.can_move, m.can_trash,
                        m.can_download, m.can_add_children, m.web_view_link
                    FROM drive_items i
                    JOIN drive_accounts d ON d.drive_id = i.drive_id
                    LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                    WHERE d.user_id = %s
                      AND i.drive_id = ANY(%s)
                      AND i.parent_item_id IS NULL
                      AND COALESCE(m.is_trashed, FALSE) = FALSE
                      AND COALESCE(m.is_shared_with_me, FALSE) = FALSE
                      AND (%s = FALSE OR i.tipe_item = 'folder')
                    ORDER BY (CASE WHEN i.tipe_item = 'folder' THEN 0 ELSE 1 END), LOWER(i.nama_item)
                    LIMIT %s
                    """,
                    (user_id, drive_ids, folders_only, limit),
                )
            else:
                cur.execute(
                    """
                    SELECT
                        i.item_id, i.drive_id, i.parent_item_id, i.provider_item_id,
                        i.nama_item, i.tipe_item, i.ukuran_file, i.is_private,
                        i.created_at, i.updated_at, d.provider, d.account_email,
                        m.mime_type, m.provider_parent_id, m.is_shared_with_me,
                        m.owned_by_me, m.can_rename, m.can_move, m.can_trash,
                        m.can_download, m.can_add_children, m.web_view_link
                    FROM drive_items i
                    JOIN drive_accounts d ON d.drive_id = i.drive_id
                    LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                    WHERE d.user_id = %s
                      AND i.drive_id = ANY(%s)
                      AND i.parent_item_id = %s
                      AND COALESCE(m.is_trashed, FALSE) = FALSE
                      AND (%s = FALSE OR i.tipe_item = 'folder')
                    ORDER BY (CASE WHEN i.tipe_item = 'folder' THEN 0 ELSE 1 END), LOWER(i.nama_item)
                    LIMIT %s
                    """,
                    (user_id, drive_ids, parent_item_id, folders_only, limit),
                )
            rows = cur.fetchall()
        return [self._item_row_to_response(r) for r in rows]

    def _handle_provider_failure(
        self,
        conn: psycopg.Connection,
        *,
        drive_row: dict,
        error: ProviderAdapterError,
    ) -> None:
        if error.requires_reauth:
            drive_id: UUID = drive_row["drive_id"]
            credential_ref = drive_row["credential_ref"] or build_credential_ref(
                drive_row["provider"], drive_id
            )
            self._mark_drive_needs_auth(
                conn,
                drive_id=drive_id,
                credential_ref=credential_ref,
                message=error.message,
            )

    def _mark_drive_needs_auth(
        self,
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
        credential_ref: str,
        message: str,
    ) -> None:
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO drive_account_states (
                    drive_id, credential_ref, connection_status, last_error_message, updated_at
                )
                VALUES (%s, %s, 'needs_auth', %s, %s)
                ON CONFLICT (drive_id) DO UPDATE SET
                    connection_status = 'needs_auth',
                    last_error_message = EXCLUDED.last_error_message,
                    updated_at = EXCLUDED.updated_at
                """,
                (drive_id, credential_ref, message, now),
            )
        conn.commit()

    @staticmethod
    def _item_row_to_response(row: dict) -> DriveItemResponse:
        mime_type = row.get("mime_type") or (
            GOOGLE_FOLDER_MIME_TYPE
            if row["tipe_item"] == "folder"
            else "application/octet-stream"
        )
        parent_prov = row.get("provider_parent_id")
        return DriveItemResponse(
            item_id=row["item_id"],
            drive_id=row["drive_id"],
            provider=row.get("provider") or PROVIDER_GOOGLE_DRIVE,
            account_email=row["account_email"] or str(row["drive_id"]),
            parent_item_id=row["parent_item_id"],
            provider_item_id=row["provider_item_id"],
            nama_item=row["nama_item"],
            tipe_item=row["tipe_item"],
            mime_type=mime_type,
            ukuran_file=row["ukuran_file"],
            is_private=bool(row["is_private"]),
            created_at=row["created_at"],
            updated_at=row["updated_at"],
            parents=[parent_prov] if parent_prov else [],
            shared=bool(row.get("is_shared_with_me")),
            owned_by_me=bool(row.get("owned_by_me", True)),
            web_view_link=row.get("web_view_link"),
            capabilities=DriveItemCapabilitiesResponse(
                can_edit=bool(row.get("can_rename")),
                can_rename=bool(row.get("can_rename")),
                can_delete=bool(row.get("can_trash")),
                can_trash=bool(row.get("can_trash")),
                can_move_item_within_drive=bool(row.get("can_move")),
                can_add_children=bool(row.get("can_add_children")),
                can_download=bool(row.get("can_download")),
            ),
            owner_name=row.get("owner_name"),
            owner_email=row.get("owner_email"),
        )

    def _fetch_drive_row_by_id(
        self,
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
    ) -> dict | None:
        """Internal lookup used strictly AFTER ownership or sharing authorization succeeds."""
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    d.drive_id,
                    d.user_id,
                    d.provider,
                    d.account_email,
                    d.remote_account_id,
                    s.credential_ref,
                    s.provider_metadata_json,
                    COALESCE(s.connection_status, 'connected') AS connection_status
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.drive_id = %s
                """,
                (drive_id,),
            )
            return cur.fetchone()

    @staticmethod
    def _fetch_drive_provider(conn: psycopg.Connection, *, drive_id: UUID) -> str:
        with conn.cursor() as cur:
            cur.execute("SELECT provider FROM drive_accounts WHERE drive_id = %s", (drive_id,))
            row = cur.fetchone()
        return (row["provider"] if row and row.get("provider") else PROVIDER_GOOGLE_DRIVE)

    @staticmethod
    def _fetch_item_provider_path(
        conn: psycopg.Connection, *, item_id: UUID | None
    ) -> str | None:
        if item_id is None:
            return None
        with conn.cursor() as cur:
            cur.execute(
                "SELECT provider_path FROM drive_item_metadata WHERE item_id = %s",
                (item_id,),
            )
            row = cur.fetchone()
        if row and row.get("provider_path"):
            return str(row["provider_path"])
        return None

    @staticmethod
    def _update_descendant_provider_paths(
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
        old_prefix: str,
        new_prefix: str,
    ) -> None:
        like_pattern = f"{old_prefix}/%"
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE drive_item_metadata m
                SET provider_path = %s || SUBSTRING(m.provider_path FROM %s)
                FROM drive_items i
                WHERE i.item_id = m.item_id
                  AND i.drive_id = %s
                  AND m.provider_path LIKE %s
                """,
                (new_prefix, len(old_prefix) + 1, drive_id, like_pattern),
            )

    def _resolve_write_target(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID | None,
        parent_item_id: UUID | None,
        parent_provider_id: str | None,
    ) -> tuple[dict, UUID | None, str | None, ItemAccessContext | None]:
        """Resolves either an owned drive target or an upload-permitted shared folder target."""
        if drive_id is not None:
            owned_drive = self._fetch_owned_drive_row(conn, user_id=user_id, drive_id=drive_id)
            if owned_drive is not None:
                resolved_parent_item_id, resolved_parent_provider_id = (
                    self._resolve_parent_in_drive(
                        conn,
                        user_id=user_id,
                        drive_id=drive_id,
                        parent_item_id=parent_item_id,
                        parent_provider_id=parent_provider_id,
                    )
                )
                return owned_drive, resolved_parent_item_id, resolved_parent_provider_id, None

        if parent_item_id is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tujuan tidak ditemukan.",
            )

        access = self._sharing.authorize_item_access(
            conn,
            user_id=user_id,
            item_id=parent_item_id,
            required_permission="upload",
        )
        parent_row = access.item_row
        if parent_row["tipe_item"] != "folder":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Tujuan unggah harus berupa folder.",
            )
        if drive_id is not None and drive_id != parent_row["drive_id"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Folder tujuan tidak berada pada akun drive yang dipilih.",
            )
        target_drive = self._fetch_drive_row_by_id(conn, drive_id=parent_row["drive_id"])
        if target_drive is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tujuan tidak ditemukan.",
            )
        return target_drive, parent_item_id, parent_row["provider_item_id"], access

    @staticmethod
    def _apply_collaborator_scope(
        item: DriveItemResponse,
        *,
        access: ItemAccessContext,
        child_is_descendant: bool,
    ) -> DriveItemResponse:
        owner_row = access.item_row
        caps = build_collaborator_capabilities(
            is_folder=(item.tipe_item == "folder"),
            permissions=access.permissions,
            is_descendant=child_is_descendant,
            provider_can_download=item.capabilities.can_download,
            provider_can_add_children=item.capabilities.can_add_children,
            provider_can_trash=item.capabilities.can_trash,
        )
        return item.model_copy(
            update={
                "owned_by_me": False,
                "is_shared_access": True,
                "owner_name": owner_row.get("owner_name"),
                "owner_email": owner_row.get("owner_email"),
                "collaborator_permissions": sorted(access.permissions),
                "shared_root_item_id": access.shared_root_item_id,
                "capabilities": caps,
            }
        )

    def _build_collaborator_breadcrumbs(
        self,
        conn: psycopg.Connection,
        *,
        item_id: UUID,
        shared_root_item_id: UUID | None,
    ) -> list[BreadcrumbItemResponse]:
        """Builds breadcrumbs strictly bounded at `shared_root_item_id` (no Owner parent leaks)."""
        crumbs: list[BreadcrumbItemResponse] = []
        visited: set[UUID] = set()
        current_id: UUID | None = item_id

        for _ in range(_MAX_ANCESTOR_DEPTH):
            if current_id is None or current_id in visited:
                break
            visited.add(current_id)
            with conn.cursor() as cur:
                cur.execute(
                    """
                    SELECT
                        i.item_id,
                        i.drive_id,
                        i.parent_item_id,
                        i.provider_item_id,
                        i.nama_item,
                        i.tipe_item,
                        COALESCE(d.account_email, '') AS account_email
                    FROM drive_items i
                    JOIN drive_accounts d ON d.drive_id = i.drive_id
                    WHERE i.item_id = %s
                    """,
                    (current_id,),
                )
                row = cur.fetchone()
            if row is None:
                break
            if row["tipe_item"] == "folder":
                crumbs.append(
                    BreadcrumbItemResponse(
                        item_id=row["item_id"],
                        drive_id=row["drive_id"],
                        account_email=row["account_email"],
                        provider_item_id=row["provider_item_id"],
                        nama_item=row["nama_item"],
                    )
                )
            if shared_root_item_id is not None and row["item_id"] == shared_root_item_id:
                break
            current_id = row["parent_item_id"]

        crumbs.reverse()
        return crumbs

    def _search_shared_items_for_user(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        query: str,
        limit: int,
    ) -> list[DriveItemResponse]:
        """Searches accepted shared items and their descendants accessible to `user_id`."""
        like_pattern = f"%{query.lower()}%"
        with conn.cursor() as cur:
            cur.execute(
                """
                WITH RECURSIVE accessible_tree AS (
                    SELECT
                        i.item_id,
                        i.drive_id,
                        i.parent_item_id,
                        i.provider_item_id,
                        i.nama_item,
                        i.tipe_item,
                        i.ukuran_file,
                        i.is_private,
                        i.created_at,
                        i.updated_at,
                        sm.permission,
                        s.item_id AS shared_root_item_id,
                        FALSE AS is_descendant,
                        0 AS depth,
                        ARRAY[i.item_id] AS visited_path
                    FROM share_members sm
                    JOIN shares s ON s.share_id = sm.share_id
                    JOIN drive_items i ON i.item_id = s.item_id
                    WHERE sm.user_id = %s
                      AND sm.invitation_status = 'accepted'
                      AND s.is_active = TRUE
                      AND i.is_private = FALSE

                    UNION ALL

                    SELECT
                        c.item_id,
                        c.drive_id,
                        c.parent_item_id,
                        c.provider_item_id,
                        c.nama_item,
                        c.tipe_item,
                        c.ukuran_file,
                        c.is_private,
                        c.created_at,
                        c.updated_at,
                        t.permission,
                        t.shared_root_item_id,
                        TRUE AS is_descendant,
                        t.depth + 1 AS depth,
                        t.visited_path || c.item_id
                    FROM accessible_tree t
                    JOIN drive_items c ON c.parent_item_id = t.item_id
                    WHERE c.drive_id = t.drive_id
                      AND t.depth < 32
                      AND NOT (c.item_id = ANY(t.visited_path))
                )
                SELECT DISTINCT ON (t.item_id)
                    t.item_id,
                    t.drive_id,
                    t.parent_item_id,
                    t.provider_item_id,
                    t.nama_item,
                    t.tipe_item,
                    t.ukuran_file,
                    t.is_private,
                    t.created_at,
                    t.updated_at,
                    t.permission,
                    t.shared_root_item_id,
                    t.is_descendant,
                    COALESCE(d.account_email, '') AS account_email,
                    u.nama AS owner_name,
                    u.email AS owner_email,
                    m.mime_type,
                    m.provider_parent_id,
                    COALESCE(m.can_trash, TRUE) AS can_trash,
                    COALESCE(m.can_download, TRUE) AS can_download,
                    COALESCE(m.can_add_children, t.tipe_item = 'folder') AS can_add_children,
                    m.web_view_link
                FROM accessible_tree t
                JOIN drive_accounts d ON d.drive_id = t.drive_id
                JOIN users u ON u.user_id = d.user_id
                LEFT JOIN drive_item_metadata m ON m.item_id = t.item_id
                WHERE LOWER(t.nama_item) LIKE %s
                  AND COALESCE(m.is_trashed, FALSE) = FALSE
                ORDER BY t.item_id, t.is_descendant ASC
                LIMIT %s
                """,
                (user_id, like_pattern, limit),
            )
            rows = list(cur.fetchall())

        results: list[DriveItemResponse] = []
        for r in rows:
            from .sharing_service import parse_permissions

            perms = frozenset(parse_permissions(r["permission"]))
            caps = build_collaborator_capabilities(
                is_folder=(r["tipe_item"] == "folder"),
                permissions=perms,
                is_descendant=bool(r["is_descendant"]),
                provider_can_download=bool(r["can_download"]),
                provider_can_add_children=bool(r["can_add_children"]),
                provider_can_trash=bool(r["can_trash"]),
            )
            mime_type = r.get("mime_type") or (
                GOOGLE_FOLDER_MIME_TYPE
                if r["tipe_item"] == "folder"
                else "application/octet-stream"
            )
            parent_prov = r.get("provider_parent_id")
            results.append(
                DriveItemResponse(
                    item_id=r["item_id"],
                    drive_id=r["drive_id"],
                    account_email=r["account_email"],
                    parent_item_id=r["parent_item_id"],
                    provider_item_id=r["provider_item_id"],
                    nama_item=r["nama_item"],
                    tipe_item=r["tipe_item"],
                    mime_type=mime_type,
                    ukuran_file=r["ukuran_file"],
                    is_private=bool(r["is_private"]),
                    created_at=r["created_at"],
                    updated_at=r["updated_at"],
                    parents=[parent_prov] if parent_prov else [],
                    shared=True,
                    owned_by_me=False,
                    web_view_link=r.get("web_view_link"),
                    capabilities=caps,
                    owner_name=r.get("owner_name"),
                    owner_email=r.get("owner_email"),
                    collaborator_permissions=sorted(perms),
                    is_shared_access=True,
                    shared_root_item_id=r["shared_root_item_id"],
                )
            )
        return results
