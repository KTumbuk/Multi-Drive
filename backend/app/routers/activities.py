"""Protected permission-aware Activity History REST endpoints (Milestone 6)."""

from __future__ import annotations

from datetime import datetime
from uuid import UUID

import psycopg
from fastapi import APIRouter, Depends, Query, Request, status

from ..dependencies import AuthenticatedContext, get_current_auth, get_db_connection
from ..schemas import ActivityListResponse, ActivityLogItemResponse
from ..services.activity_service import ActivityService

router = APIRouter(prefix="/api/v1/activities", tags=["Riwayat Aktivitas"])


def _get_activity_service(request: Request) -> ActivityService:
    return request.app.state.activity_service


@router.get(
    "",
    response_model=ActivityListResponse,
    status_code=status.HTTP_200_OK,
)
def list_activities(
    limit: int = Query(default=25, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    activity_type: str | None = Query(default=None),
    category: str | None = Query(default=None),
    item_id: UUID | None = Query(default=None),
    date_from: datetime | None = Query(default=None),
    date_to: datetime | None = Query(default=None),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: ActivityService = Depends(_get_activity_service),
) -> ActivityListResponse:
    """Lists newest-first activity history visible to the authenticated user."""
    return service.list_activities(
        conn,
        viewer_user_id=auth.user_id,
        limit=limit,
        offset=offset,
        activity_type=activity_type,
        category=category,
        item_id=item_id,
        date_from=date_from,
        date_to=date_to,
    )


@router.get(
    "/{activity_id}",
    response_model=ActivityLogItemResponse,
    status_code=status.HTTP_200_OK,
)
def get_activity(
    activity_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: ActivityService = Depends(_get_activity_service),
) -> ActivityLogItemResponse:
    """Returns a single visible activity entry or 404 if unauthorized/missing."""
    return service.get_activity(
        conn, viewer_user_id=auth.user_id, activity_id=activity_id
    )
