"""Protected REST endpoints for Milestone 5: Sharing, Collaborator Invitations,
Private/Shared Status, and Shared With Me.
"""

from __future__ import annotations

from uuid import UUID

import psycopg
from fastapi import APIRouter, Depends, Query, Request, status

from ..dependencies import AuthenticatedContext, get_current_auth, get_db_connection
from ..schemas import (
    CreateShareRequest,
    InviteMemberRequest,
    ItemShareStatusResponse,
    MessageResponse,
    ReceivedInvitationResponse,
    SharedWithMeItemResponse,
    ShareMemberResponse,
    ShareSummaryResponse,
    UpdateMemberPermissionRequest,
    UpdateSharingStatusRequest,
)
from ..services.sharing_service import SharingService

router = APIRouter(prefix="/api/v1", tags=["Berbagi & Kolaborasi"])


def _get_sharing_service(request: Request) -> SharingService:
    return request.app.state.sharing_service


@router.post(
    "/shares",
    response_model=ShareSummaryResponse,
    status_code=status.HTTP_201_CREATED,
)
def create_share(
    payload: CreateShareRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ShareSummaryResponse:
    """Creates or updates an active share for an item owned by the authenticated user."""
    return service.create_share(
        conn,
        owner_id=auth.user_id,
        item_id=payload.item_id,
        recipient_email=payload.recipient_email,
        permissions=payload.permissions,
    )


@router.get(
    "/shares",
    response_model=list[ShareSummaryResponse],
    status_code=status.HTTP_200_OK,
)
def list_shares(
    item_id: UUID | None = Query(default=None),
    active_only: bool = Query(default=False),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> list[ShareSummaryResponse]:
    """Lists shares created by the authenticated Owner."""
    return service.list_owner_shares(
        conn,
        owner_id=auth.user_id,
        item_id=item_id,
        active_only=active_only,
    )


@router.get(
    "/shares/{share_id}",
    response_model=ShareSummaryResponse,
    status_code=status.HTTP_200_OK,
)
def get_share(
    share_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ShareSummaryResponse:
    """Returns details and collaborators for one share owned by the authenticated user."""
    return service.get_owner_share(conn, owner_id=auth.user_id, share_id=share_id)


@router.delete(
    "/shares/{share_id}",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def revoke_share(
    share_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> MessageResponse:
    """Revokes an active share, revokes collaborators, and restores item to Privat."""
    msg = service.revoke_share(conn, owner_id=auth.user_id, share_id=share_id)
    return MessageResponse(message=msg)


@router.post(
    "/shares/{share_id}/members",
    response_model=ShareMemberResponse,
    status_code=status.HTTP_201_CREATED,
)
def invite_member(
    share_id: UUID,
    payload: InviteMemberRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ShareMemberResponse:
    """Invites a registered Multi Drive user to an active share owned by the authenticated user."""
    return service.invite_member(
        conn,
        owner_id=auth.user_id,
        share_id=share_id,
        email=payload.email,
        permissions=payload.permissions,
    )


@router.get(
    "/shares/{share_id}/members",
    response_model=list[ShareMemberResponse],
    status_code=status.HTTP_200_OK,
)
def list_share_members(
    share_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> list[ShareMemberResponse]:
    """Lists collaborators and invitation statuses for an owned share."""
    return service.list_share_members(conn, owner_id=auth.user_id, share_id=share_id)


@router.patch(
    "/shares/{share_id}/members/{member_id}",
    response_model=ShareMemberResponse,
    status_code=status.HTTP_200_OK,
)
def update_member_permission(
    share_id: UUID,
    member_id: UUID,
    payload: UpdateMemberPermissionRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ShareMemberResponse:
    """Updates collaborator permissions for an owned share."""
    return service.update_member_permission(
        conn,
        owner_id=auth.user_id,
        share_id=share_id,
        member_id=member_id,
        permissions=payload.permissions,
    )


@router.delete(
    "/shares/{share_id}/members/{member_id}",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def remove_member(
    share_id: UUID,
    member_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> MessageResponse:
    """Removes a collaborator's access from an owned share."""
    msg = service.remove_member(
        conn,
        owner_id=auth.user_id,
        share_id=share_id,
        member_id=member_id,
    )
    return MessageResponse(message=msg)


@router.get(
    "/invitations",
    response_model=list[ReceivedInvitationResponse],
    status_code=status.HTTP_200_OK,
)
def list_invitations(
    status_filter: str | None = Query(default=None, alias="status"),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> list[ReceivedInvitationResponse]:
    """Lists collaboration invitations received by the authenticated user."""
    return service.list_invitations(
        conn,
        user_id=auth.user_id,
        status_filter=status_filter,
    )


@router.post(
    "/invitations/{member_id}/accept",
    response_model=ReceivedInvitationResponse,
    status_code=status.HTTP_200_OK,
)
def accept_invitation(
    member_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ReceivedInvitationResponse:
    """Accepts a pending collaboration invitation for the authenticated recipient."""
    return service.accept_invitation(conn, user_id=auth.user_id, member_id=member_id)


@router.post(
    "/invitations/{member_id}/reject",
    response_model=ReceivedInvitationResponse,
    status_code=status.HTTP_200_OK,
)
def reject_invitation(
    member_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ReceivedInvitationResponse:
    """Rejects a pending collaboration invitation for the authenticated recipient."""
    return service.reject_invitation(conn, user_id=auth.user_id, member_id=member_id)


@router.get(
    "/shared-with-me",
    response_model=list[SharedWithMeItemResponse],
    status_code=status.HTTP_200_OK,
)
def list_shared_with_me(
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> list[SharedWithMeItemResponse]:
    """Lists active, accepted shared files & folders accessible to the Collaborator."""
    return service.list_shared_with_me(conn, user_id=auth.user_id)


@router.get(
    "/items/{item_id}/share",
    response_model=ItemShareStatusResponse,
    status_code=status.HTTP_200_OK,
)
def get_item_share_status(
    item_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ItemShareStatusResponse:
    """Returns the Owner's sharing status and active collaborators for an owned item."""
    return service.get_item_share_status(conn, owner_id=auth.user_id, item_id=item_id)


@router.patch(
    "/items/{item_id}/sharing-status",
    response_model=ItemShareStatusResponse,
    status_code=status.HTTP_200_OK,
)
def update_item_sharing_status(
    item_id: UUID,
    payload: UpdateSharingStatusRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: SharingService = Depends(_get_sharing_service),
) -> ItemShareStatusResponse:
    """Updates an owned item's `is_private` status; setting private revokes active shares."""
    return service.update_item_sharing_status(
        conn,
        owner_id=auth.user_id,
        item_id=item_id,
        is_private=payload.is_private,
    )
