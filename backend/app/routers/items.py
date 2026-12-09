"""Protected centralized File Explorer, Search, and Drive Quota REST endpoints.

Every route validates the authenticated Multi Drive user (`auth.user_id`) and
strictly enforces per-user ownership on every `drive_id` and `item_id`.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path
from urllib.parse import quote
from uuid import UUID

import psycopg
from fastapi import (
    APIRouter,
    Depends,
    File,
    Form,
    HTTPException,
    Query,
    Request,
    UploadFile,
    status,
)
from fastapi.responses import StreamingResponse

from ..dependencies import AuthenticatedContext, get_current_auth, get_db_connection
from ..schemas import (
    BreadcrumbItemResponse,
    CreateFolderRequest,
    DriveItemResponse,
    DriveQuotaResponse,
    FileListResponse,
    MessageResponse,
    MoveItemRequest,
    RenameItemRequest,
)
from ..services.file_manager_service import FileManagerService

router = APIRouter(prefix="/api/v1", tags=["Manajemen File"])


def _get_file_service(request: Request) -> FileManagerService:
    return request.app.state.file_manager_service


def _parse_page_tokens(
    *,
    drive_id: UUID | None,
    page_token: str | None,
    page_tokens_json: str | None,
) -> dict[str, str]:
    tokens: dict[str, str] = {}
    if page_tokens_json and page_tokens_json.strip():
        try:
            decoded = json.loads(page_tokens_json)
            if isinstance(decoded, dict):
                for k, v in decoded.items():
                    if isinstance(k, str) and isinstance(v, str) and v.strip():
                        tokens[k.strip()] = v.strip()
        except json.JSONDecodeError:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Format parameter page_tokens_json tidak valid.",
            ) from None
    if drive_id is not None and page_token and page_token.strip():
        tokens[str(drive_id)] = page_token.strip()
    return tokens


@router.get(
    "/items",
    response_model=FileListResponse,
    status_code=status.HTTP_200_OK,
)
def list_items(
    drive_id: UUID | None = Query(default=None),
    parent_item_id: UUID | None = Query(default=None),
    parent_provider_id: str | None = Query(default=None),
    shared_with_me: bool = Query(default=False),
    folders_only: bool = Query(default=False),
    refresh: bool = Query(default=True),
    page_token: str | None = Query(default=None),
    page_tokens_json: str | None = Query(default=None),
    page_size: int = Query(default=50, ge=1, le=100),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> FileListResponse:
    """Lists files & folders across one or all connected drives belonging to the authenticated user."""
    tokens = _parse_page_tokens(
        drive_id=drive_id,
        page_token=page_token,
        page_tokens_json=page_tokens_json,
    )
    return service.list_items(
        conn,
        user_id=auth.user_id,
        drive_id=drive_id,
        parent_item_id=parent_item_id,
        parent_provider_id=parent_provider_id,
        shared_with_me=shared_with_me,
        folders_only=folders_only,
        refresh=refresh,
        page_tokens_by_drive=tokens,
        page_size=page_size,
    )


@router.get(
    "/drives/{drive_id}/items",
    response_model=FileListResponse,
    status_code=status.HTTP_200_OK,
)
def list_drive_items(
    drive_id: UUID,
    parent_item_id: UUID | None = Query(default=None),
    parent_provider_id: str | None = Query(default=None),
    shared_with_me: bool = Query(default=False),
    folders_only: bool = Query(default=False),
    refresh: bool = Query(default=True),
    page_token: str | None = Query(default=None),
    page_size: int = Query(default=50, ge=1, le=100),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> FileListResponse:
    """Lists files & folders inside one specific owned drive account."""
    tokens = {str(drive_id): page_token.strip()} if page_token and page_token.strip() else {}
    return service.list_items(
        conn,
        user_id=auth.user_id,
        drive_id=drive_id,
        parent_item_id=parent_item_id,
        parent_provider_id=parent_provider_id,
        shared_with_me=shared_with_me,
        folders_only=folders_only,
        refresh=refresh,
        page_tokens_by_drive=tokens,
        page_size=page_size,
    )


@router.get(
    "/drives/{drive_id}/quota",
    response_model=DriveQuotaResponse,
    status_code=status.HTTP_200_OK,
)
def get_drive_quota(
    drive_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveQuotaResponse:
    """Retrieves real provider-reported storage quota via rclone and updates `drive_accounts`."""
    return service.get_drive_quota(conn, user_id=auth.user_id, drive_id=drive_id)


@router.get(
    "/search",
    response_model=FileListResponse,
    status_code=status.HTTP_200_OK,
)
def search_items(
    q: str = Query(..., min_length=1, max_length=200),
    drive_id: UUID | None = Query(default=None),
    page_token: str | None = Query(default=None),
    page_tokens_json: str | None = Query(default=None),
    page_size: int = Query(default=50, ge=1, le=100),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> FileListResponse:
    """Searches files by name across all connected drives owned by the authenticated user."""
    tokens = _parse_page_tokens(
        drive_id=drive_id,
        page_token=page_token,
        page_tokens_json=page_tokens_json,
    )
    return service.search_items(
        conn,
        user_id=auth.user_id,
        query=q,
        drive_id=drive_id,
        page_tokens_by_drive=tokens,
        page_size=page_size,
    )


@router.post(
    "/items/folders",
    response_model=DriveItemResponse,
    status_code=status.HTTP_201_CREATED,
)
def create_folder(
    payload: CreateFolderRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveItemResponse:
    """Creates a real folder in the selected owned drive and updates `drive_items`."""
    return service.create_folder(
        conn,
        user_id=auth.user_id,
        drive_id=payload.drive_id,
        name=payload.name,
        parent_item_id=payload.parent_item_id,
        parent_provider_id=payload.parent_provider_id,
    )


@router.post(
    "/items/upload",
    response_model=DriveItemResponse,
    status_code=status.HTTP_201_CREATED,
)
async def upload_file(
    drive_id: UUID | None = Form(default=None),
    parent_item_id: UUID | None = Form(default=None),
    parent_provider_id: str | None = Form(default=None),
    filename: str | None = Form(default=None),
    file: UploadFile = File(...),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveItemResponse:
    """Streams an uploaded file to a temporary file on disk (bounded RAM) and transfers it via Rclone."""
    target_name = (filename or file.filename or "").strip()
    if not target_name:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Nama file unggahan tidak boleh kosong.",
        )

    tmp_fd, tmp_path_str = tempfile.mkstemp(prefix="multidrive_upload_")
    tmp_path = Path(tmp_path_str)
    try:
        with os.fdopen(tmp_fd, "wb") as out_fp:
            while True:
                chunk = await file.read(65536)
                if not chunk:
                    break
                out_fp.write(chunk)
        await file.close()

        return service.upload_file(
            conn,
            user_id=auth.user_id,
            drive_id=drive_id,
            local_path=tmp_path,
            filename=target_name,
            mime_type=file.content_type or "application/octet-stream",
            parent_item_id=parent_item_id,
            parent_provider_id=parent_provider_id,
        )
    finally:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass


@router.get(
    "/items/{item_id}",
    response_model=DriveItemResponse,
    status_code=status.HTTP_200_OK,
)
def get_item(
    item_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveItemResponse:
    """Returns metadata for a single item owned by the authenticated user."""
    return service.get_item(conn, user_id=auth.user_id, item_id=item_id)


@router.get(
    "/items/{item_id}/breadcrumbs",
    response_model=list[BreadcrumbItemResponse],
    status_code=status.HTTP_200_OK,
)
def get_item_breadcrumbs(
    item_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> list[BreadcrumbItemResponse]:
    """Resolves ordered ancestor folder breadcrumbs for an owned item."""
    return service.get_breadcrumbs(conn, user_id=auth.user_id, item_id=item_id)


@router.get("/items/{item_id}/download")
def download_item(
    item_id: UUID,
    export_mime_type: str | None = Query(default=None),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> StreamingResponse:
    """Streams real cloud file content (or Workspace export) securely without storing it in PostgreSQL."""
    stream = service.open_download_stream(
        conn,
        user_id=auth.user_id,
        item_id=item_id,
        export_mime_type=export_mime_type,
    )
    encoded_name = quote(stream.filename, safe="")
    headers = {
        "Content-Disposition": f"attachment; filename*=UTF-8''{encoded_name}",
        "Cache-Control": "no-store",
    }
    if stream.content_length is not None:
        headers["Content-Length"] = str(stream.content_length)
    return StreamingResponse(
        stream.chunks,
        media_type=stream.content_type,
        headers=headers,
    )


@router.patch(
    "/items/{item_id}",
    response_model=DriveItemResponse,
    status_code=status.HTTP_200_OK,
)
def rename_item(
    item_id: UUID,
    payload: RenameItemRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveItemResponse:
    """Renames a real remote file or folder and updates `drive_items`."""
    return service.rename_item(
        conn,
        user_id=auth.user_id,
        item_id=item_id,
        new_name=payload.name,
    )


@router.post(
    "/items/{item_id}/move",
    response_model=DriveItemResponse,
    status_code=status.HTTP_200_OK,
)
def move_item(
    item_id: UUID,
    payload: MoveItemRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveItemResponse:
    """Moves an item within the SAME connected drive, preserving parent hierarchy."""
    return service.move_item(
        conn,
        user_id=auth.user_id,
        item_id=item_id,
        destination_parent_item_id=payload.destination_parent_item_id,
        destination_parent_provider_id=payload.destination_parent_provider_id,
    )


@router.delete(
    "/items/{item_id}",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def trash_item(
    item_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> MessageResponse:
    """Moves an owned item to Google Drive Trash (never permanently deletes)."""
    msg = service.trash_item(conn, user_id=auth.user_id, item_id=item_id)
    return MessageResponse(message=msg)


@router.get(
    "/trash",
    response_model=FileListResponse,
    status_code=status.HTTP_200_OK,
)
def list_trashed_items(
    drive_id: UUID | None = Query(default=None),
    q: str | None = Query(default=None, max_length=200),
    page_token: str | None = Query(default=None),
    page_tokens_json: str | None = Query(default=None),
    page_size: int = Query(default=50, ge=1, le=100),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> FileListResponse:
    """Lists trashed files & folders across connected Google Drive accounts."""
    tokens = _parse_page_tokens(
        drive_id=drive_id,
        page_token=page_token,
        page_tokens_json=page_tokens_json,
    )
    return service.list_trashed_items(
        conn,
        user_id=auth.user_id,
        drive_id=drive_id,
        search_query=q,
        page_tokens_by_drive=tokens,
        page_size=page_size,
    )


@router.post(
    "/trash/{item_id}/restore",
    response_model=DriveItemResponse,
    status_code=status.HTTP_200_OK,
)
def restore_trashed_item(
    item_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> DriveItemResponse:
    """Restores an owned item from Google Drive Trash."""
    return service.restore_trashed_item(
        conn,
        user_id=auth.user_id,
        item_id=item_id,
    )


@router.delete(
    "/trash/{item_id}",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def delete_item_permanently(
    item_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> MessageResponse:
    """Permanently deletes an owned item from Google Drive Trash."""
    msg = service.delete_item_permanently(
        conn,
        user_id=auth.user_id,
        item_id=item_id,
    )
    return MessageResponse(message=msg)


@router.delete(
    "/trash",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def empty_trash(
    drive_id: UUID | None = Query(default=None),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: FileManagerService = Depends(_get_file_service),
) -> MessageResponse:
    """Permanently empties Trash for one or all connected Google Drive accounts."""
    msg = service.empty_trash(
        conn,
        user_id=auth.user_id,
        drive_id=drive_id,
    )
    return MessageResponse(message=msg)
