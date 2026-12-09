"""Protected per-drive Storage Capacity Dashboard REST endpoints (Milestone 6)."""

from __future__ import annotations

from uuid import UUID

import psycopg
from fastapi import APIRouter, Depends, Query, Request, status

from ..dependencies import AuthenticatedContext, get_current_auth, get_db_connection
from ..schemas import CapacityDashboardResponse, DriveCapacityItemResponse
from ..services.capacity_service import CapacityService

router = APIRouter(prefix="/api/v1/drives", tags=["Kapasitas Penyimpanan"])


def _get_capacity_service(request: Request) -> CapacityService:
    return request.app.state.capacity_service


@router.get(
    "/capacity",
    response_model=CapacityDashboardResponse,
    status_code=status.HTTP_200_OK,
)
def get_capacity_dashboard(
    refresh: bool = Query(default=False),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: CapacityService = Depends(_get_capacity_service),
) -> CapacityDashboardResponse:
    """Returns per-drive storage capacity for all drives owned by the authenticated user."""
    return service.get_dashboard(conn, user_id=auth.user_id, refresh=refresh)


@router.get(
    "/{drive_id}/capacity",
    response_model=DriveCapacityItemResponse,
    status_code=status.HTTP_200_OK,
)
def get_drive_capacity(
    drive_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: CapacityService = Depends(_get_capacity_service),
) -> DriveCapacityItemResponse:
    """Returns cached storage capacity and freshness state for one owned drive."""
    return service.get_drive_capacity(conn, user_id=auth.user_id, drive_id=drive_id)


@router.post(
    "/{drive_id}/capacity/refresh",
    response_model=DriveCapacityItemResponse,
    status_code=status.HTTP_200_OK,
)
def refresh_drive_capacity(
    drive_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: CapacityService = Depends(_get_capacity_service),
) -> DriveCapacityItemResponse:
    """Explicitly refreshes one owned drive's storage quota from its provider."""
    return service.refresh_drive_capacity(
        conn, user_id=auth.user_id, drive_id=drive_id
    )
