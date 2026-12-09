"""Reusable multi-cloud provider adapters, capability declarations, and registry (Milestone 8).

Conceptual hierarchy:
    CloudDriveProviderAdapter (common interface)
      ├── HybridGoogleDriveAdapter (Google Drive: rclone + Google Drive API v3)
      ├── OneDriveAdapter (Microsoft OneDrive via rclone `onedrive` backend)
      ├── DropboxAdapter (Dropbox via rclone `dropbox` backend)
      └── CloudProviderRegistry (dispatches by `ctx.effective_provider`)
"""

from __future__ import annotations

from collections.abc import Iterator
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from .google_drive_adapter import (
    GOOGLE_FOLDER_MIME_TYPE,
    CloudDriveProviderAdapter,
    HybridGoogleDriveAdapter,
    ProviderAdapterError,
    RemoteDownloadStream,
    RemoteDriveCapabilities,
    RemoteDriveItem,
    RemoteFileListPage,
)
from .oauth_base import (
    PROVIDER_DROPBOX,
    PROVIDER_GOOGLE_DRIVE,
    PROVIDER_ONEDRIVE,
    normalize_provider_key,
)
from .rclone_runner import (
    IsolatedDriveContext,
    RcloneError,
    RcloneQuotaInfo,
    RcloneRunner,
    join_remote_path,
    validate_remote_path,
    validate_single_segment_name,
)


@dataclass(frozen=True)
class ProviderCapabilities:
    """Explicit provider-level capability declaration (never assumes identical behavior)."""

    provider: str
    display_name: str
    supports_listing: bool = True
    supports_upload: bool = True
    supports_download: bool = True
    supports_create_folder: bool = True
    supports_rename: bool = True
    supports_move: bool = True
    supports_delete_or_trash: bool = True
    supports_search: bool = True
    supports_quota: bool = True
    supports_shared_with_me: bool = False
    supports_workspace_export: bool = False
    supports_trash_management: bool = False
    delete_semantics: str = "trash"
    supported_account_types: tuple[str, ...] = ()
    limitations: tuple[str, ...] = ()


GOOGLE_DRIVE_CAPABILITIES = ProviderCapabilities(
    provider=PROVIDER_GOOGLE_DRIVE,
    display_name="Google Drive",
    supports_shared_with_me=True,
    supports_workspace_export=True,
    supports_trash_management=True,
    delete_semantics="google_drive_trash",
    supported_account_types=("Personal Google", "Google Workspace"),
    limitations=(
        "Pemindahan file dibatasi pada akun Google Drive yang sama.",
    ),
)

ONEDRIVE_CAPABILITIES = ProviderCapabilities(
    provider=PROVIDER_ONEDRIVE,
    display_name="Microsoft OneDrive",
    supports_shared_with_me=False,
    supports_workspace_export=False,
    delete_semantics="onedrive_recycle_bin",
    supported_account_types=("Personal Microsoft", "Work or School (konfigurasi tenant)"),
    limitations=(
        "Pencarian berjalan melalui pemindaian metadata `rclone lsjson --recursive` pada akun.",
        "Bagian 'Dibagikan kepada Saya' bawaan OneDrive tidak ditampilkan di Multi Drive (berbagi menggunakan sistem berbagi Multi Drive).",
        "Tidak mendukung ekspor dokumen Google Workspace.",
    ),
)

DROPBOX_CAPABILITIES = ProviderCapabilities(
    provider=PROVIDER_DROPBOX,
    display_name="Dropbox",
    supports_shared_with_me=False,
    supports_workspace_export=False,
    delete_semantics="dropbox_deleted_files",
    supported_account_types=("Personal Dropbox", "Dropbox Business (cakupan folder personal)"),
    limitations=(
        "Pencarian berjalan melalui pemindaian metadata `rclone lsjson --recursive` pada akun.",
        "Penghapusan memindahkan item ke Dropbox Deleted Files sesuai retensi akun Dropbox.",
        "Kuota tim Dropbox Business tertentu dapat mengembalikan kapasitas total tidak tersedia.",
        "Tidak mendukung ekspor dokumen Google Workspace.",
    ),
)


def _parse_rfc3339(raw: object) -> datetime | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    try:
        return datetime.fromisoformat(raw.strip().replace("Z", "+00:00"))
    except ValueError:
        return None


def _lsjson_entry_to_remote_item(
    entry: dict,
    *,
    parent_remote_path: str = "",
) -> RemoteDriveItem:
    is_dir = bool(entry.get("IsDir"))
    name = str(entry.get("Name") or "Tanpa Nama")
    raw_path = str(entry.get("Path") or "").strip("/")
    resolved_path = raw_path or (
        f"{parent_remote_path}/{name}".strip("/") if parent_remote_path else name
    )
    native_id = str(entry.get("ID") or "").strip() or f"path:{resolved_path}"
    mime_type = (
        GOOGLE_FOLDER_MIME_TYPE
        if is_dir
        else str(entry.get("MimeType") or "application/octet-stream")
    )
    size_raw = entry.get("Size")
    size_bytes = None if is_dir or size_raw is None else int(size_raw)
    mod_time = _parse_rfc3339(entry.get("ModTime"))

    parent_dir = ""
    if "/" in resolved_path:
        parent_dir = resolved_path.rsplit("/", 1)[0]
    parents = (f"path:{parent_dir}",) if parent_dir else ("root",)

    return RemoteDriveItem(
        provider_item_id=native_id,
        name=name,
        mime_type=mime_type,
        size_bytes=size_bytes,
        created_at=mod_time,
        updated_at=mod_time,
        parents=parents,
        shared=False,
        owned_by_me=True,
        trashed=False,
        web_view_link=None,
        remote_path=resolved_path,
        capabilities=RemoteDriveCapabilities(
            can_edit=True,
            can_rename=True,
            can_delete=True,
            can_trash=True,
            can_move_item_within_drive=True,
            can_add_children=is_dir,
            can_download=not is_dir,
        ),
    )


class RclonePathProviderAdapter(CloudDriveProviderAdapter):
    """Reusable rclone-first adapter for path-addressed cloud backends (OneDrive & Dropbox)."""

    def __init__(
        self,
        *,
        capabilities: ProviderCapabilities,
        rclone_runner: RcloneRunner | None = None,
    ) -> None:
        self._capabilities = capabilities
        self._rclone = rclone_runner or RcloneRunner()

    @property
    def capabilities(self) -> ProviderCapabilities:
        return self._capabilities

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
        del page_token
        if shared_with_me:
            return RemoteFileListPage(items=(), next_page_token=None)

        base_path = self._resolve_parent_path(folder_provider_id, parent_remote_path)
        recursive = bool(search_query and search_query.strip())
        try:
            entries = self._rclone.lsjson_path(
                ctx,
                remote_path=base_path,
                dirs_only=folders_only,
                recursive=recursive,
            )
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        needle = (search_query or "").strip().lower()
        items: list[RemoteDriveItem] = []
        for entry in entries:
            item = _lsjson_entry_to_remote_item(entry, parent_remote_path=base_path)
            if folders_only and not item.is_folder:
                continue
            if needle and needle not in item.name.lower():
                continue
            items.append(item)
            if len(items) >= page_size:
                break
        return RemoteFileListPage(items=tuple(items), next_page_token=None)

    def list_folder_via_rclone(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> tuple[RemoteDriveItem, ...]:
        base_path = self._resolve_parent_path(folder_provider_id, parent_remote_path)
        try:
            entries = self._rclone.lsjson_path(ctx, remote_path=base_path)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None
        return tuple(
            _lsjson_entry_to_remote_item(e, parent_remote_path=base_path)
            for e in entries
        )

    def get_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        remote_path: str | None = None,
    ) -> RemoteDriveItem:
        safe_path = validate_remote_path(
            remote_path or self._strip_path_prefix(provider_item_id)
        )
        if not safe_path:
            raise ProviderAdapterError(
                "Path item tidak tersedia untuk penyedia ini.",
                code="invalid_remote_path",
                status_code=400,
            )
        parent_path = safe_path.rsplit("/", 1)[0] if "/" in safe_path else ""
        target_name = safe_path.rsplit("/", 1)[-1]
        siblings = self.list_folder_via_rclone(ctx, parent_remote_path=parent_path)
        for item in siblings:
            if (
                (item.remote_path and item.remote_path == safe_path)
                or item.provider_item_id == provider_item_id
                or item.name == target_name
            ):
                return item
        raise ProviderAdapterError(
            f"Item tidak ditemukan di {self._capabilities.display_name}.",
            code="remote_not_found",
            status_code=404,
        )

    def create_folder(
        self,
        ctx: IsolatedDriveContext,
        *,
        name: str,
        parent_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> RemoteDriveItem:
        safe_name = validate_single_segment_name(name, item_label="folder")
        base_path = self._resolve_parent_path(parent_provider_id, parent_remote_path)
        target_path = join_remote_path(base_path, safe_name)
        try:
            self._rclone.mkdir_path(ctx, remote_path=target_path)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        for child in self.list_folder_via_rclone(ctx, parent_remote_path=base_path):
            if child.is_folder and (child.name == safe_name or child.remote_path == target_path):
                return child
        return RemoteDriveItem(
            provider_item_id=f"path:{target_path}",
            name=safe_name,
            mime_type=GOOGLE_FOLDER_MIME_TYPE,
            remote_path=target_path,
            parents=(f"path:{base_path}",) if base_path else ("root",),
            capabilities=RemoteDriveCapabilities(
                can_edit=True,
                can_rename=True,
                can_delete=True,
                can_trash=True,
                can_move_item_within_drive=True,
                can_add_children=True,
                can_download=False,
            ),
        )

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
        safe_name = validate_single_segment_name(filename, item_label="file")
        base_path = self._resolve_parent_path(parent_provider_id, parent_remote_path)
        target_path = join_remote_path(base_path, safe_name)
        try:
            self._rclone.upload_file_path(
                ctx,
                local_path=local_path,
                remote_path=target_path,
            )
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        for child in self.list_folder_via_rclone(ctx, parent_remote_path=base_path):
            if not child.is_folder and (child.name == safe_name or child.remote_path == target_path):
                return child
        return RemoteDriveItem(
            provider_item_id=f"path:{target_path}",
            name=safe_name,
            mime_type=mime_type or "application/octet-stream",
            size_bytes=local_path.stat().st_size if local_path.exists() else None,
            remote_path=target_path,
            parents=(f"path:{base_path}",) if base_path else ("root",),
            capabilities=RemoteDriveCapabilities(
                can_edit=True,
                can_rename=True,
                can_delete=True,
                can_trash=True,
                can_move_item_within_drive=True,
                can_add_children=False,
                can_download=True,
            ),
        )

    def open_download_stream(
        self,
        ctx: IsolatedDriveContext,
        *,
        item: RemoteDriveItem,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        if export_mime_type:
            raise ProviderAdapterError(
                f"{self._capabilities.display_name} tidak mendukung ekspor dokumen Google Workspace.",
                code="unsupported_export",
                status_code=400,
            )
        safe_path = validate_remote_path(
            item.remote_path or self._strip_path_prefix(item.provider_item_id) or item.name
        )

        def _iter() -> Iterator[bytes]:
            try:
                yield from self._rclone.stream_download_remote_path(
                    ctx, remote_path=safe_path
                )
            except RcloneError as exc:
                raise ProviderAdapterError(
                    exc.message,
                    code=exc.code,
                    status_code=exc.status_code,
                    requires_reauth=exc.requires_reauth,
                ) from None

        return RemoteDownloadStream(
            filename=item.name,
            content_type=item.mime_type or "application/octet-stream",
            content_length=item.size_bytes,
            chunks=_iter(),
        )

    def rename_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_name: str,
        remote_path: str | None = None,
        is_folder: bool = False,
    ) -> RemoteDriveItem:
        safe_new = validate_single_segment_name(new_name, item_label="item")
        src_path = validate_remote_path(
            remote_path or self._strip_path_prefix(provider_item_id)
        )
        if not src_path:
            raise ProviderAdapterError(
                "Path item sumber tidak tersedia.",
                code="invalid_remote_path",
                status_code=400,
            )
        parent_path = src_path.rsplit("/", 1)[0] if "/" in src_path else ""
        dst_path = join_remote_path(parent_path, safe_new)
        try:
            self._rclone.moveto_path(ctx, src_remote_path=src_path, dst_remote_path=dst_path)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        try:
            return self.get_item(ctx, provider_item_id=provider_item_id, remote_path=dst_path)
        except ProviderAdapterError:
            return RemoteDriveItem(
                provider_item_id=provider_item_id,
                name=safe_new,
                mime_type=GOOGLE_FOLDER_MIME_TYPE if is_folder else "application/octet-stream",
                remote_path=dst_path,
                parents=(f"path:{parent_path}",) if parent_path else ("root",),
                capabilities=RemoteDriveCapabilities(
                    can_edit=True,
                    can_rename=True,
                    can_delete=True,
                    can_trash=True,
                    can_move_item_within_drive=True,
                    can_add_children=is_folder,
                    can_download=not is_folder,
                ),
            )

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
        del previous_parent_ids
        src_path = validate_remote_path(
            remote_path or self._strip_path_prefix(provider_item_id)
        )
        if not src_path:
            raise ProviderAdapterError(
                "Path item sumber tidak tersedia.",
                code="invalid_remote_path",
                status_code=400,
            )
        target_parent = self._resolve_parent_path(
            new_parent_provider_id, new_parent_remote_path
        )
        leaf_name = src_path.rsplit("/", 1)[-1]
        dst_path = join_remote_path(target_parent, leaf_name)
        try:
            self._rclone.moveto_path(ctx, src_remote_path=src_path, dst_remote_path=dst_path)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

        try:
            return self.get_item(ctx, provider_item_id=provider_item_id, remote_path=dst_path)
        except ProviderAdapterError:
            return RemoteDriveItem(
                provider_item_id=provider_item_id,
                name=leaf_name,
                mime_type=GOOGLE_FOLDER_MIME_TYPE if is_folder else "application/octet-stream",
                remote_path=dst_path,
                parents=(f"path:{target_parent}",) if target_parent else ("root",),
                capabilities=RemoteDriveCapabilities(
                    can_edit=True,
                    can_rename=True,
                    can_delete=True,
                    can_trash=True,
                    can_move_item_within_drive=True,
                    can_add_children=is_folder,
                    can_download=not is_folder,
                ),
            )

    def move_to_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        remote_path: str | None = None,
        is_folder: bool = False,
    ) -> None:
        safe_path = validate_remote_path(
            remote_path or self._strip_path_prefix(provider_item_id)
        )
        if not safe_path:
            raise ProviderAdapterError(
                "Path item yang akan dihapus tidak tersedia.",
                code="invalid_remote_path",
                status_code=400,
            )
        try:
            self._rclone.delete_path(ctx, remote_path=safe_path, is_dir=is_folder)
        except RcloneError as exc:
            raise ProviderAdapterError(
                exc.message,
                code=exc.code,
                status_code=exc.status_code,
                requires_reauth=exc.requires_reauth,
            ) from None

    def _trash_unsupported_error(self) -> ProviderAdapterError:
        return ProviderAdapterError(
            f"Pengelolaan Sampah langsung belum didukung untuk {self._capabilities.display_name}. "
            f"Kelola item terhapus langsung melalui portal web {self._capabilities.display_name}.",
            code="trash_unsupported",
            status_code=400,
        )

    def list_trashed_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        search_query: str | None = None,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        del ctx, search_query, page_token, page_size
        raise self._trash_unsupported_error()

    def restore_from_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        del ctx, provider_item_id
        raise self._trash_unsupported_error()

    def delete_permanently(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        del ctx, provider_item_id
        raise self._trash_unsupported_error()

    def empty_trash(
        self,
        ctx: IsolatedDriveContext,
    ) -> None:
        del ctx
        raise self._trash_unsupported_error()

    @staticmethod
    def _strip_path_prefix(raw: str | None) -> str:
        if not raw:
            return ""
        val = raw.strip()
        return val[5:] if val.startswith("path:") else ""

    @classmethod
    def _resolve_parent_path(
        cls,
        folder_provider_id: str | None,
        parent_remote_path: str | None,
    ) -> str:
        if parent_remote_path is not None:
            return validate_remote_path(parent_remote_path)
        stripped = cls._strip_path_prefix(folder_provider_id)
        return validate_remote_path(stripped)


class OneDriveAdapter(RclonePathProviderAdapter):
    """Microsoft OneDrive adapter backed by rclone `onedrive` backend."""

    def __init__(self, *, rclone_runner: RcloneRunner | None = None) -> None:
        super().__init__(
            capabilities=ONEDRIVE_CAPABILITIES,
            rclone_runner=rclone_runner,
        )


class DropboxAdapter(RclonePathProviderAdapter):
    """Dropbox adapter backed by rclone `dropbox` backend."""

    def __init__(self, *, rclone_runner: RcloneRunner | None = None) -> None:
        super().__init__(
            capabilities=DROPBOX_CAPABILITIES,
            rclone_runner=rclone_runner,
        )


class CloudProviderRegistry(CloudDriveProviderAdapter):
    """Common provider facade dispatching operations to the adapter for `ctx.effective_provider`."""

    def __init__(
        self,
        *,
        google_adapter: CloudDriveProviderAdapter | None = None,
        onedrive_adapter: CloudDriveProviderAdapter | None = None,
        dropbox_adapter: CloudDriveProviderAdapter | None = None,
        rclone_runner: RcloneRunner | None = None,
    ) -> None:
        shared_rclone = rclone_runner or RcloneRunner()
        self._adapters: dict[str, CloudDriveProviderAdapter] = {
            PROVIDER_GOOGLE_DRIVE: google_adapter
            or HybridGoogleDriveAdapter(rclone_runner=shared_rclone),
            PROVIDER_ONEDRIVE: onedrive_adapter
            or OneDriveAdapter(rclone_runner=shared_rclone),
            PROVIDER_DROPBOX: dropbox_adapter
            or DropboxAdapter(rclone_runner=shared_rclone),
        }
        self._capabilities: dict[str, ProviderCapabilities] = {
            PROVIDER_GOOGLE_DRIVE: GOOGLE_DRIVE_CAPABILITIES,
            PROVIDER_ONEDRIVE: ONEDRIVE_CAPABILITIES,
            PROVIDER_DROPBOX: DROPBOX_CAPABILITIES,
        }

    def get_adapter(self, provider: str) -> CloudDriveProviderAdapter:
        key = normalize_provider_key(provider)
        adapter = self._adapters.get(key)
        if adapter is None:
            raise ProviderAdapterError(
                f"Penyedia cloud '{provider}' tidak tersedia.",
                code="unsupported_provider",
                status_code=400,
            )
        return adapter

    def get_capabilities(self, provider: str) -> ProviderCapabilities:
        key = normalize_provider_key(provider)
        return self._capabilities[key]

    def all_capabilities(self) -> tuple[ProviderCapabilities, ...]:
        return (
            self._capabilities[PROVIDER_GOOGLE_DRIVE],
            self._capabilities[PROVIDER_ONEDRIVE],
            self._capabilities[PROVIDER_DROPBOX],
        )

    def _for_ctx(self, ctx: IsolatedDriveContext) -> CloudDriveProviderAdapter:
        return self.get_adapter(ctx.effective_provider)

    def get_quota(self, ctx: IsolatedDriveContext) -> RcloneQuotaInfo:
        return self._for_ctx(ctx).get_quota(ctx)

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
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.list_items(
                ctx,
                folder_provider_id=folder_provider_id,
                shared_with_me=shared_with_me,
                search_query=search_query,
                folders_only=folders_only,
                page_token=page_token,
                page_size=page_size,
            )
        return adapter.list_items(
            ctx,
            folder_provider_id=folder_provider_id,
            parent_remote_path=parent_remote_path,
            shared_with_me=shared_with_me,
            search_query=search_query,
            folders_only=folders_only,
            page_token=page_token,
            page_size=page_size,
        )

    def list_folder_via_rclone(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> tuple[RemoteDriveItem, ...]:
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.list_folder_via_rclone(
                ctx, folder_provider_id=folder_provider_id
            )
        return adapter.list_folder_via_rclone(
            ctx,
            folder_provider_id=folder_provider_id,
            parent_remote_path=parent_remote_path,
        )

    def get_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        remote_path: str | None = None,
    ) -> RemoteDriveItem:
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.get_item(ctx, provider_item_id=provider_item_id)
        return adapter.get_item(
            ctx, provider_item_id=provider_item_id, remote_path=remote_path
        )

    def create_folder(
        self,
        ctx: IsolatedDriveContext,
        *,
        name: str,
        parent_provider_id: str | None = None,
        parent_remote_path: str | None = None,
    ) -> RemoteDriveItem:
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.create_folder(
                ctx, name=name, parent_provider_id=parent_provider_id
            )
        return adapter.create_folder(
            ctx,
            name=name,
            parent_provider_id=parent_provider_id,
            parent_remote_path=parent_remote_path,
        )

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
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.upload_file(
                ctx,
                local_path=local_path,
                filename=filename,
                mime_type=mime_type,
                parent_provider_id=parent_provider_id,
            )
        return adapter.upload_file(
            ctx,
            local_path=local_path,
            filename=filename,
            mime_type=mime_type,
            parent_provider_id=parent_provider_id,
            parent_remote_path=parent_remote_path,
        )

    def open_download_stream(
        self,
        ctx: IsolatedDriveContext,
        *,
        item: RemoteDriveItem,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        return self._for_ctx(ctx).open_download_stream(
            ctx, item=item, export_mime_type=export_mime_type
        )

    def rename_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_name: str,
        remote_path: str | None = None,
        is_folder: bool = False,
    ) -> RemoteDriveItem:
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.rename_item(
                ctx, provider_item_id=provider_item_id, new_name=new_name
            )
        return adapter.rename_item(
            ctx,
            provider_item_id=provider_item_id,
            new_name=new_name,
            remote_path=remote_path,
            is_folder=is_folder,
        )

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
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            return adapter.move_item(
                ctx,
                provider_item_id=provider_item_id,
                new_parent_provider_id=new_parent_provider_id,
                previous_parent_ids=previous_parent_ids,
            )
        return adapter.move_item(
            ctx,
            provider_item_id=provider_item_id,
            new_parent_provider_id=new_parent_provider_id,
            previous_parent_ids=previous_parent_ids,
            remote_path=remote_path,
            new_parent_remote_path=new_parent_remote_path,
            is_folder=is_folder,
        )

    def move_to_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        remote_path: str | None = None,
        is_folder: bool = False,
    ) -> None:
        adapter = self._for_ctx(ctx)
        if ctx.effective_provider == PROVIDER_GOOGLE_DRIVE:
            adapter.move_to_trash(ctx, provider_item_id=provider_item_id)
            return
        adapter.move_to_trash(
            ctx,
            provider_item_id=provider_item_id,
            remote_path=remote_path,
            is_folder=is_folder,
        )

    def list_trashed_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        search_query: str | None = None,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        return self._for_ctx(ctx).list_trashed_items(
            ctx,
            search_query=search_query,
            page_token=page_token,
            page_size=page_size,
        )

    def restore_from_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        return self._for_ctx(ctx).restore_from_trash(
            ctx,
            provider_item_id=provider_item_id,
        )

    def delete_permanently(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        self._for_ctx(ctx).delete_permanently(
            ctx,
            provider_item_id=provider_item_id,
        )

    def empty_trash(
        self,
        ctx: IsolatedDriveContext,
    ) -> None:
        self._for_ctx(ctx).empty_trash(ctx)
