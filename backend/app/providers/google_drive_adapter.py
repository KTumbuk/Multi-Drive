"""Unified Cloud Drive Provider Adapter (Rclone + Google Drive API v3 hybrid).

Architecture rationale (per Milestone 4 Section 3 & 4):
- Uses controlled, per-account isolated **Rclone** (`--config /dev/null` +
  per-drive process env) for:
  - Storage quota inspection (`rclone about --json`)
  - Streaming file uploads (`rclone copyto` from chunked temp file — bounded RAM)
  - Remote folder snapshot listing (`rclone lsjson`)
  - Folder creation (`rclone mkdir`) where appropriate
- Uses official **Google Drive API v3** (strictly scoped to the drive's isolated
  server-side access token) where **native provider item ID precision**,
  **pagination (`nextPageToken`)**, **Google capabilities**, **Shared With Me**,
  and **Google Workspace exports** are required:
  - Paginated listing with `capabilities` & `parents`
  - Exact ID-based rename, move (same drive), and trash (`{"trashed": true}`)
  - Exact ID-based streaming download (`alt=media`) & Google Workspace export
  - Remote filename search across a drive

Every operation is strictly isolated per `drive_id`; no shared remote or token
is ever reused across accounts or users.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from collections.abc import Iterator
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

import httpx

from .rclone_runner import (
    IsolatedDriveContext,
    RcloneError,
    RcloneQuotaInfo,
    RcloneRunner,
    validate_provider_folder_id,
    validate_single_segment_name,
)

GOOGLE_FOLDER_MIME_TYPE = "application/vnd.google-apps.folder"
_DRIVE_FILES_ENDPOINT = "https://www.googleapis.com/drive/v3/files"
_FILE_FIELDS = (
    "id,name,mimeType,size,createdTime,modifiedTime,trashedTime,explicitlyTrashed,"
    "parents,shared,ownedByMe,trashed,webViewLink,"
    "capabilities(canEdit,canRename,canDelete,canTrash,canMoveItemWithinDrive,"
    "canAddChildren,canDownload)"
)


class ProviderAdapterError(RuntimeError):
    """Normalized provider failure with safe Indonesian message."""

    def __init__(
        self,
        message: str,
        *,
        code: str = "provider_error",
        status_code: int = 502,
        requires_reauth: bool = False,
    ) -> None:
        super().__init__(message)
        self.message = message
        self.code = code
        self.status_code = status_code
        self.requires_reauth = requires_reauth


@dataclass(frozen=True)
class RemoteDriveCapabilities:
    can_edit: bool = False
    can_rename: bool = False
    can_delete: bool = False
    can_trash: bool = False
    can_move_item_within_drive: bool = False
    can_add_children: bool = False
    can_download: bool = False


@dataclass(frozen=True)
class RemoteDriveItem:
    provider_item_id: str
    name: str
    mime_type: str
    size_bytes: int | None = None
    created_at: datetime | None = None
    updated_at: datetime | None = None
    parents: tuple[str, ...] = ()
    shared: bool = False
    owned_by_me: bool = True
    trashed: bool = False
    trashed_at: datetime | None = None
    explicitly_trashed: bool | None = None
    web_view_link: str | None = None
    capabilities: RemoteDriveCapabilities = RemoteDriveCapabilities()
    remote_path: str | None = None

    @property
    def is_folder(self) -> bool:
        return self.mime_type == GOOGLE_FOLDER_MIME_TYPE

    @property
    def normalized_type(self) -> str:
        return "folder" if self.is_folder else "file"

    @property
    def primary_parent_provider_id(self) -> str | None:
        return self.parents[0] if self.parents else None


@dataclass(frozen=True)
class RemoteFileListPage:
    items: tuple[RemoteDriveItem, ...]
    next_page_token: str | None = None


@dataclass(frozen=True)
class RemoteDownloadStream:
    filename: str
    content_type: str
    content_length: int | None
    chunks: Iterator[bytes]


class CloudDriveProviderAdapter(ABC):
    """Abstract controlled provider adapter consumed by domain services."""

    @abstractmethod
    def get_quota(self, ctx: IsolatedDriveContext) -> RcloneQuotaInfo:
        """Retrieves real provider-reported storage quota via rclone."""

    @abstractmethod
    def list_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
        parent_remote_path: str | None = None,
        shared_with_me: bool = False,
        search_query: str | None = None,
        folders_only: bool = False,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        """Lists remote items with native provider IDs, parents, and capabilities."""

    @abstractmethod
    def list_folder_via_rclone(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> tuple[RemoteDriveItem, ...]:
        """Lists a folder directly via `rclone lsjson` for metadata verification/sync."""

    @abstractmethod
    def get_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        remote_path: str | None = None,
    ) -> RemoteDriveItem:
        """Retrieves authoritative metadata for one remote item by provider ID or path."""

    @abstractmethod
    def create_folder(
        self,
        ctx: IsolatedDriveContext,
        *,
        name: str,
        parent_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> RemoteDriveItem:
        """Creates a folder in the specified parent (or root) and returns its native metadata."""

    @abstractmethod
    def upload_file(
        self,
        ctx: IsolatedDriveContext,
        *,
        local_path: Path,
        filename: str,
        mime_type: str,
        parent_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> RemoteDriveItem:
        """Uploads a file from disk via rclone and returns its authoritative native metadata."""

    @abstractmethod
    def open_download_stream(
        self,
        ctx: IsolatedDriveContext,
        *,
        item: RemoteDriveItem,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        """Streams file bytes (or Workspace export bytes) without buffering full file in RAM."""

    @abstractmethod
    def rename_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_name: str,
        remote_path: str | None = None,
        is_folder: bool = False,
    ) -> RemoteDriveItem:
        """Renames an exact remote item by provider ID or path."""

    @abstractmethod
    def move_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_parent_provider_id: str,
        previous_parent_ids: tuple[str, ...],
        remote_path: str | None = None,
        new_parent_remote_path: str | None = None,
        is_folder: bool = False,
    ) -> RemoteDriveItem:
        """Moves an exact remote item within the SAME drive account."""

    @abstractmethod
    def move_to_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        remote_path: str | None = None,
        is_folder: bool = False,
    ) -> None:
        """Moves an exact remote item to Trash / Recycle Bin (or provider deleted files)."""

    def list_trashed_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        search_query: str | None = None,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        """Lists items currently in Trash / Recycle Bin for the drive."""
        raise ProviderAdapterError(
            "Pengelolaan Sampah belum didukung untuk penyedia cloud ini.",
            code="trash_unsupported",
            status_code=400,
        )

    def restore_from_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        """Restores a trashed remote item back to active Drive."""
        raise ProviderAdapterError(
            "Pemulihan item dari Sampah belum didukung untuk penyedia cloud ini.",
            code="trash_unsupported",
            status_code=400,
        )

    def delete_permanently(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        """Permanently deletes a trashed remote item."""
        raise ProviderAdapterError(
            "Penghapusan permanen item dari Sampah belum didukung untuk penyedia cloud ini.",
            code="trash_unsupported",
            status_code=400,
        )

    def empty_trash(
        self,
        ctx: IsolatedDriveContext,
    ) -> None:
        """Permanently empties all trashed items in the drive."""
        raise ProviderAdapterError(
            "Kosongkan Sampah belum didukung untuk penyedia cloud ini.",
            code="trash_unsupported",
            status_code=400,
        )


class HybridGoogleDriveAdapter(CloudDriveProviderAdapter):
    """Production Google Drive adapter combining controlled Rclone + Google Drive API v3."""

    def __init__(
        self,
        *,
        rclone_runner: RcloneRunner | None = None,
        timeout_seconds: float = 25.0,
        http_client: httpx.Client | None = None,
    ) -> None:
        self._rclone = rclone_runner or RcloneRunner()
        self._timeout = timeout_seconds
        self._http_client = http_client

    @property
    def rclone(self) -> RcloneRunner:
        return self._rclone

    def get_quota(self, ctx: IsolatedDriveContext) -> RcloneQuotaInfo:
        try:
            return self._rclone.about(ctx)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

    def list_folder_via_rclone(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
    ) -> tuple[RemoteDriveItem, ...]:
        try:
            entries = self._rclone.lsjson(ctx, folder_id=folder_provider_id)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        parent_tuple = (folder_provider_id,) if folder_provider_id else ()
        items: list[RemoteDriveItem] = []
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            item_id = str(entry.get("ID") or "").strip()
            name = str(entry.get("Name") or "").strip()
            if not item_id or not name:
                continue
            is_dir = bool(entry.get("IsDir"))
            mime_type = (
                GOOGLE_FOLDER_MIME_TYPE
                if is_dir
                else str(entry.get("MimeType") or "application/octet-stream")
            )
            raw_size = entry.get("Size")
            size_bytes = (
                int(raw_size)
                if isinstance(raw_size, int) and raw_size >= 0 and not is_dir
                else None
            )
            mod_time = _parse_rfc3339(entry.get("ModTime"))
            items.append(
                RemoteDriveItem(
                    provider_item_id=item_id,
                    name=name,
                    mime_type=mime_type,
                    size_bytes=size_bytes,
                    updated_at=mod_time,
                    parents=parent_tuple,
                    capabilities=RemoteDriveCapabilities(
                        can_edit=True,
                        can_rename=True,
                        can_trash=True,
                        can_move_item_within_drive=True,
                        can_add_children=is_dir,
                        can_download=not is_dir,
                    ),
                )
            )
        return tuple(items)

    def list_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
        shared_with_me: bool = False,
        search_query: str | None = None,
        folders_only: bool = False,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        safe_page_size = max(1, min(100, page_size))
        clauses = ["trashed = false"]

        cleaned_search = (search_query or "").strip()
        if cleaned_search:
            escaped = _escape_drive_query_literal(cleaned_search)
            clauses.append(f"name contains '{escaped}'")
        elif shared_with_me and not folder_provider_id:
            clauses.append("sharedWithMe = true")
        else:
            parent = validate_provider_folder_id(folder_provider_id) or "root"
            clauses.append(f"'{_escape_drive_query_literal(parent)}' in parents")

        if folders_only:
            clauses.append(f"mimeType = '{GOOGLE_FOLDER_MIME_TYPE}'")

        params: dict[str, str] = {
            "q": " and ".join(clauses),
            "pageSize": str(safe_page_size),
            "orderBy": "folder,name_natural",
            "fields": f"nextPageToken,files({_FILE_FIELDS})",
            "supportsAllDrives": "true",
            "includeItemsFromAllDrives": "true",
        }
        if page_token and page_token.strip():
            params["pageToken"] = page_token.strip()

        res = self._drive_request("GET", _DRIVE_FILES_ENDPOINT, ctx, params=params)
        data = self._decode_or_raise(res, op_label="memuat daftar file")
        raw_files = data.get("files") if isinstance(data.get("files"), list) else []
        items = tuple(
            _parse_google_file(f) for f in raw_files if isinstance(f, dict) and f.get("id")
        )
        next_token = data.get("nextPageToken")
        return RemoteFileListPage(
            items=items,
            next_page_token=str(next_token) if isinstance(next_token, str) and next_token else None,
        )

    def get_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        safe_id = _require_provider_id(provider_item_id)
        res = self._drive_request(
            "GET",
            f"{_DRIVE_FILES_ENDPOINT}/{safe_id}",
            ctx,
            params={"fields": _FILE_FIELDS, "supportsAllDrives": "true"},
        )
        data = self._decode_or_raise(res, op_label="mengambil detail item")
        return _parse_google_file(data)

    def create_folder(
        self,
        ctx: IsolatedDriveContext,
        *,
        name: str,
        parent_provider_id: str | None = None,
    ) -> RemoteDriveItem:
        try:
            safe_name = validate_single_segment_name(name, item_label="folder")
            safe_parent = validate_provider_folder_id(parent_provider_id)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message, code=exc.code, status_code=exc.status_code
            ) from None

        # Create folder via Drive API v3 so we receive the exact native provider_item_id
        # atomically (even if another folder with the same name exists in Google Drive).
        body: dict = {
            "name": safe_name,
            "mimeType": GOOGLE_FOLDER_MIME_TYPE,
        }
        if safe_parent is not None:
            body["parents"] = [safe_parent]

        res = self._drive_request(
            "POST",
            _DRIVE_FILES_ENDPOINT,
            ctx,
            params={"fields": _FILE_FIELDS, "supportsAllDrives": "true"},
            json=body,
        )
        data = self._decode_or_raise(res, op_label="membuat folder")
        return _parse_google_file(data)

    def upload_file(
        self,
        ctx: IsolatedDriveContext,
        *,
        local_path: Path,
        filename: str,
        mime_type: str,
        parent_provider_id: str | None = None,
    ) -> RemoteDriveItem:
        """Uploads file via controlled Rclone (`copyto`), then resolves exact Google ID."""
        try:
            safe_name = validate_single_segment_name(filename, item_label="file")
            safe_parent = validate_provider_folder_id(parent_provider_id)
            self._rclone.upload_file(
                ctx,
                local_path=local_path,
                filename=safe_name,
                parent_folder_id=safe_parent,
            )
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        # Locate the exact uploaded item (newest match in that parent folder) to obtain
        # authoritative provider_item_id, capabilities, size, and timestamps.
        parent_clause = f"'{_escape_drive_query_literal(safe_parent or 'root')}' in parents"
        name_clause = f"name = '{_escape_drive_query_literal(safe_name)}'"
        res = self._drive_request(
            "GET",
            _DRIVE_FILES_ENDPOINT,
            ctx,
            params={
                "q": f"trashed = false and {parent_clause} and {name_clause}",
                "orderBy": "modifiedTime desc",
                "pageSize": "5",
                "fields": f"files({_FILE_FIELDS})",
                "supportsAllDrives": "true",
                "includeItemsFromAllDrives": "true",
            },
        )
        data = self._decode_or_raise(res, op_label="memverifikasi hasil unggahan")
        files = data.get("files") if isinstance(data.get("files"), list) else []
        for entry in files:
            if isinstance(entry, dict) and entry.get("mimeType") != GOOGLE_FOLDER_MIME_TYPE:
                return _parse_google_file(entry)
        if files and isinstance(files[0], dict):
            return _parse_google_file(files[0])
        raise ProviderAdapterError(
            "File berhasil diunggah tetapi metadata tidak ditemukan di Google Drive.",
            code="uploaded_item_not_found",
            status_code=502,
        )

    def open_download_stream(
        self,
        ctx: IsolatedDriveContext,
        *,
        item: RemoteDriveItem,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        """Streams actual file content directly from Google Drive by exact provider_item_id."""
        safe_id = _require_provider_id(item.provider_item_id)
        is_workspace = (
            item.mime_type.startswith("application/vnd.google-apps.")
            and not item.is_folder
        )
        if is_workspace:
            if not export_mime_type:
                raise ProviderAdapterError(
                    "Format ekspor wajib dipilih untuk dokumen Google Workspace.",
                    code="export_format_required",
                    status_code=400,
                )
            url = f"{_DRIVE_FILES_ENDPOINT}/{safe_id}/export"
            params = {"mimeType": export_mime_type}
            fallback_content_type = export_mime_type
            expected_len = None
        else:
            url = f"{_DRIVE_FILES_ENDPOINT}/{safe_id}"
            params = {"alt": "media", "supportsAllDrives": "true"}
            fallback_content_type = item.mime_type or "application/octet-stream"
            expected_len = item.size_bytes

        headers = {"Authorization": f"Bearer {ctx.credentials.access_token}"}
        client = self._http_client or httpx.Client(
            timeout=httpx.Timeout(connect=15.0, read=120.0, write=30.0, pool=15.0)
        )
        owns_client = self._http_client is None
        req = client.build_request("GET", url, params=params, headers=headers)
        try:
            response = client.send(req, stream=True)
        except httpx.TimeoutException:
            if owns_client:
                client.close()
            raise ProviderAdapterError(
                "Koneksi unduhan ke Google Drive habis waktu.",
                code="download_timeout",
                status_code=504,
            ) from None
        except httpx.HTTPError:
            if owns_client:
                client.close()
            raise ProviderAdapterError(
                "Gagal terhubung ke Google Drive untuk mengunduh file.",
                code="download_network_error",
                status_code=503,
            ) from None

        if response.status_code != 200:
            try:
                response.read()
                self._decode_or_raise(response, op_label="mengunduh file")
            finally:
                response.close()
                if owns_client:
                    client.close()

        content_type = response.headers.get("content-type") or fallback_content_type
        raw_len = response.headers.get("content-length")
        content_length = (
            int(raw_len)
            if raw_len and raw_len.isdigit()
            else expected_len
        )

        def _iter_chunks() -> Iterator[bytes]:
            try:
                for chunk in response.iter_bytes(chunk_size=65536):
                    if chunk:
                        yield chunk
            finally:
                response.close()
                if owns_client:
                    client.close()

        return RemoteDownloadStream(
            filename=item.name,
            content_type=content_type,
            content_length=content_length,
            chunks=_iter_chunks(),
        )

    def rename_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_name: str,
    ) -> RemoteDriveItem:
        safe_id = _require_provider_id(provider_item_id)
        try:
            safe_name = validate_single_segment_name(new_name, item_label="item")
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message, code=exc.code, status_code=exc.status_code
            ) from None

        res = self._drive_request(
            "PATCH",
            f"{_DRIVE_FILES_ENDPOINT}/{safe_id}",
            ctx,
            params={"fields": _FILE_FIELDS, "supportsAllDrives": "true"},
            json={"name": safe_name},
        )
        data = self._decode_or_raise(res, op_label="mengubah nama item")
        return _parse_google_file(data)

    def move_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_parent_provider_id: str,
        previous_parent_ids: tuple[str, ...],
    ) -> RemoteDriveItem:
        safe_id = _require_provider_id(provider_item_id)
        safe_dest = validate_provider_folder_id(new_parent_provider_id) or "root"
        params: dict[str, str] = {
            "addParents": safe_dest,
            "fields": _FILE_FIELDS,
            "supportsAllDrives": "true",
        }
        cleaned_prev = [p.strip() for p in previous_parent_ids if p.strip() and p.strip() != safe_dest]
        if cleaned_prev:
            params["removeParents"] = ",".join(cleaned_prev)

        res = self._drive_request(
            "PATCH",
            f"{_DRIVE_FILES_ENDPOINT}/{safe_id}",
            ctx,
            params=params,
            json={},
        )
        data = self._decode_or_raise(res, op_label="memindahkan item")
        return _parse_google_file(data)

    def move_to_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        safe_id = _require_provider_id(provider_item_id)
        res = self._drive_request(
            "PATCH",
            f"{_DRIVE_FILES_ENDPOINT}/{safe_id}",
            ctx,
            params={"fields": "id,trashed", "supportsAllDrives": "true"},
            json={"trashed": True},
        )
        self._decode_or_raise(res, op_label="memindahkan item ke sampah")

    def list_trashed_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        search_query: str | None = None,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        safe_page_size = max(1, min(100, page_size))
        clauses = ["trashed = true"]
        cleaned_search = (search_query or "").strip()
        if cleaned_search:
            escaped = _escape_drive_query_literal(cleaned_search)
            clauses.append(f"name contains '{escaped}'")

        params: dict[str, str] = {
            "q": " and ".join(clauses),
            "pageSize": str(safe_page_size),
            "orderBy": "folder,modifiedTime desc",
            "fields": f"nextPageToken,files({_FILE_FIELDS})",
            "supportsAllDrives": "true",
            "includeItemsFromAllDrives": "true",
        }
        if page_token and page_token.strip():
            params["pageToken"] = page_token.strip()

        res = self._drive_request("GET", _DRIVE_FILES_ENDPOINT, ctx, params=params)
        data = self._decode_or_raise(res, op_label="memuat daftar sampah")
        raw_files = data.get("files") if isinstance(data.get("files"), list) else []
        parsed_items: list[RemoteDriveItem] = []
        for f in raw_files:
            if not isinstance(f, dict) or not f.get("id"):
                continue
            item = _parse_google_file(f)
            if item.explicitly_trashed is False:
                continue
            parsed_items.append(item)
        next_token = data.get("nextPageToken")
        return RemoteFileListPage(
            items=tuple(parsed_items),
            next_page_token=str(next_token) if isinstance(next_token, str) and next_token else None,
        )

    def restore_from_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        safe_id = _require_provider_id(provider_item_id)
        res = self._drive_request(
            "PATCH",
            f"{_DRIVE_FILES_ENDPOINT}/{safe_id}",
            ctx,
            params={"fields": _FILE_FIELDS, "supportsAllDrives": "true"},
            json={"trashed": False},
        )
        data = self._decode_or_raise(res, op_label="memulihkan item dari sampah")
        return _parse_google_file(data)

    def delete_permanently(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        safe_id = _require_provider_id(provider_item_id)
        res = self._drive_request(
            "DELETE",
            f"{_DRIVE_FILES_ENDPOINT}/{safe_id}",
            ctx,
            params={"supportsAllDrives": "true"},
        )
        self._decode_or_raise(res, op_label="menghapus item secara permanen")

    def empty_trash(
        self,
        ctx: IsolatedDriveContext,
    ) -> None:
        res = self._drive_request(
            "DELETE",
            f"{_DRIVE_FILES_ENDPOINT}/trash",
            ctx,
        )
        self._decode_or_raise(res, op_label="mengosongkan sampah")

    def _drive_request(
        self,
        method: str,
        url: str,
        ctx: IsolatedDriveContext,
        **kwargs,
    ) -> httpx.Response:
        headers = {
            "Authorization": f"Bearer {ctx.credentials.access_token}",
            "Accept": "application/json",
        }
        try:
            if self._http_client is not None:
                return self._http_client.request(
                    method, url, headers=headers, timeout=self._timeout, **kwargs
                )
            with httpx.Client(timeout=self._timeout) as client:
                return client.request(method, url, headers=headers, **kwargs)
        except httpx.TimeoutException:
            raise ProviderAdapterError(
                "Koneksi ke Google Drive API habis waktu. Silakan coba lagi.",
                code="drive_api_timeout",
                status_code=504,
            ) from None
        except httpx.HTTPError:
            raise ProviderAdapterError(
                "Tidak dapat menghubungi Google Drive API. Periksa koneksi jaringan server.",
                code="drive_api_network_error",
                status_code=503,
            ) from None

    @staticmethod
    def _decode_or_raise(response: httpx.Response, *, op_label: str) -> dict:
        try:
            payload = response.json() if response.content else {}
            if not isinstance(payload, dict):
                payload = {}
        except ValueError:
            payload = {}

        if 200 <= response.status_code < 300:
            return payload

        if response.status_code == 401:
            raise ProviderAdapterError(
                "Otorisasi Google Drive telah kedaluwarsa atau dicabut. "
                "Silakan lakukan Otorisasi Ulang pada menu Akun Drive.",
                code="oauth_revoked",
                status_code=401,
                requires_reauth=True,
            )
        if response.status_code == 403:
            reason = _extract_google_reason(payload)
            if reason in ("rateLimitExceeded", "userRateLimitExceeded"):
                raise ProviderAdapterError(
                    "Batas permintaan Google Drive sementara terlampaui. Coba lagi sebentar.",
                    code="rate_limited",
                    status_code=429,
                )
            if reason == "insufficientFilePermissions":
                raise ProviderAdapterError(
                    f"Anda tidak memiliki izin Google Drive untuk {op_label}.",
                    code="insufficient_permissions",
                    status_code=403,
                )
            if reason == "exportSizeLimitExceeded":
                raise ProviderAdapterError(
                    "Ukuran hasil ekspor dokumen Google Workspace melebihi batas 10 MB Google API.",
                    code="export_size_limit",
                    status_code=400,
                )
            raise ProviderAdapterError(
                f"Akses Google Drive ditolak saat {op_label}.",
                code=reason or "drive_forbidden",
                status_code=403,
            )
        if response.status_code == 404:
            raise ProviderAdapterError(
                "Item tidak ditemukan di Google Drive (mungkin sudah dipindahkan atau dihapus).",
                code="remote_not_found",
                status_code=404,
            )
        if response.status_code == 429:
            raise ProviderAdapterError(
                "Terlalu banyak permintaan ke Google Drive. Silakan coba lagi sebentar.",
                code="rate_limited",
                status_code=429,
            )
        raise ProviderAdapterError(
            f"Google Drive API gagal saat {op_label} (HTTP {response.status_code}).",
            code=f"drive_http_{response.status_code}",
            status_code=502,
        )


def _require_provider_id(raw_id: str) -> str:
    cleaned = (raw_id or "").strip()
    if not cleaned or "/" in cleaned or "\\" in cleaned or ".." in cleaned:
        raise ProviderAdapterError(
            "ID item Google Drive tidak valid.",
            code="invalid_provider_item_id",
            status_code=400,
        )
    return cleaned


def _escape_drive_query_literal(value: str) -> str:
    return value.replace("\\", "\\\\").replace("'", "\\'")


def _parse_rfc3339(raw) -> datetime | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    text = raw.strip().replace("Z", "+00:00")
    try:
        dt = datetime.fromisoformat(text)
        return dt.astimezone(timezone.utc) if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def _extract_google_reason(payload: dict) -> str | None:
    err = payload.get("error")
    if isinstance(err, dict):
        errors = err.get("errors")
        if isinstance(errors, list) and errors and isinstance(errors[0], dict):
            reason = errors[0].get("reason")
            if isinstance(reason, str):
                return reason
    return None


def _parse_google_file(entry: dict) -> RemoteDriveItem:
    raw_size = entry.get("size")
    size_bytes: int | None = None
    if isinstance(raw_size, int) and raw_size >= 0:
        size_bytes = raw_size
    elif isinstance(raw_size, str) and raw_size.isdigit():
        size_bytes = int(raw_size)

    raw_parents = entry.get("parents")
    parents = (
        tuple(str(p) for p in raw_parents if isinstance(p, str) and p)
        if isinstance(raw_parents, list)
        else ()
    )
    caps_raw = entry.get("capabilities") if isinstance(entry.get("capabilities"), dict) else {}
    capabilities = RemoteDriveCapabilities(
        can_edit=bool(caps_raw.get("canEdit")),
        can_rename=bool(caps_raw.get("canRename")),
        can_delete=bool(caps_raw.get("canDelete")),
        can_trash=bool(caps_raw.get("canTrash")),
        can_move_item_within_drive=bool(caps_raw.get("canMoveItemWithinDrive")),
        can_add_children=bool(caps_raw.get("canAddChildren")),
        can_download=bool(caps_raw.get("canDownload")),
    )
    return RemoteDriveItem(
        provider_item_id=str(entry.get("id") or ""),
        name=str(entry.get("name") or "(Tanpa Nama)"),
        mime_type=str(entry.get("mimeType") or "application/octet-stream"),
        size_bytes=size_bytes,
        created_at=_parse_rfc3339(entry.get("createdTime")),
        updated_at=_parse_rfc3339(entry.get("modifiedTime")),
        parents=parents,
        shared=bool(entry.get("shared")),
        owned_by_me=bool(entry.get("ownedByMe", True)),
        trashed=bool(entry.get("trashed")),
        trashed_at=_parse_rfc3339(entry.get("trashedTime")),
        explicitly_trashed=(
            entry.get("explicitlyTrashed")
            if isinstance(entry.get("explicitlyTrashed"), bool)
            else None
        ),
        web_view_link=str(entry["webViewLink"]) if entry.get("webViewLink") else None,
        capabilities=capabilities,
    )
