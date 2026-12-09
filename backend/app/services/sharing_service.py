"""Sharing, collaborator invitation, and backend authorization service (Milestone 5).

Security & isolation invariants:
- Every protected operation resolves `user_id` strictly from the authenticated session.
- Only the verified Owner (`drive_accounts.user_id`) may create shares, invite/remove
  collaborators, update permissions, revoke shares, or toggle `drive_items.is_private`.
- Non-owners without an active, accepted `share_members` relationship receive 404
  (preventing IDOR / `item_id` enumeration).
- Accepted collaborators without a required permission receive 403 Forbidden.
- Collaborators may NEVER rename, move, re-share, delete the shared root folder itself,
  or disconnect the Owner's cloud accounts.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime, timezone
from uuid import UUID

import psycopg
from fastapi import HTTPException, status

from ..schemas import (
    DriveItemCapabilitiesResponse,
    ItemShareStatusResponse,
    ReceivedInvitationResponse,
    SharedWithMeItemResponse,
    ShareMemberResponse,
    ShareSummaryResponse,
)
from .activity_hook import (
    NoOpSharingActivityHook,
    SharingActivityHook,
    SharingEventType,
)

_EMAIL_REGEX = re.compile(r"^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$")
_ORDERED_PERMISSIONS: tuple[str, ...] = ("view", "upload", "delete")
_VALID_INVITATION_STATUSES: frozenset[str] = frozenset(
    {"pending", "accepted", "rejected", "revoked"}
)
_MAX_FOLDER_ANCESTOR_DEPTH = 32


def normalize_permissions(
    raw_permissions: list[str] | tuple[str, ...],
    *,
    is_folder: bool,
) -> tuple[str, list[str]]:
    """Validates and normalizes collaborator permissions into canonical comma-separated form."""
    cleaned = {p.strip().lower() for p in raw_permissions if p and p.strip()}
    if not cleaned:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Pilih minimal satu izin kolaborator (view).",
        )
    unknown = cleaned - set(_ORDERED_PERMISSIONS)
    if unknown:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Izin kolaborator tidak valid. Gunakan kombinasi view, upload, atau delete.",
        )
    if "view" not in cleaned:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Izin 'view' wajib disertakan agar kolaborator dapat mengakses item.",
        )
    if not is_folder and ("upload" in cleaned or "delete" in cleaned):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Izin unggah dan hapus hanya dapat diberikan untuk folder, bukan file tunggal.",
        )
    ordered = [perm for perm in _ORDERED_PERMISSIONS if perm in cleaned]
    return ",".join(ordered), ordered


def parse_permissions(permission_str: str | None) -> list[str]:
    if not permission_str:
        return []
    tokens = {part.strip().lower() for part in permission_str.split(",") if part.strip()}
    return [perm for perm in _ORDERED_PERMISSIONS if perm in tokens]


def build_collaborator_capabilities(
    *,
    is_folder: bool,
    permissions: frozenset[str],
    is_descendant: bool,
    provider_can_download: bool,
    provider_can_add_children: bool,
    provider_can_trash: bool,
) -> DriveItemCapabilitiesResponse:
    """Computes effective UI/API capabilities for a collaborator (never rename/move)."""
    can_view = "view" in permissions
    can_upload = is_folder and "upload" in permissions and provider_can_add_children
    can_delete = is_descendant and "delete" in permissions
    return DriveItemCapabilitiesResponse(
        can_edit=False,
        can_rename=False,
        can_delete=can_delete,
        can_trash=can_delete and provider_can_trash,
        can_move_item_within_drive=False,
        can_add_children=can_upload,
        can_download=(not is_folder) and can_view and provider_can_download,
    )


@dataclass(frozen=True)
class ItemAccessContext:
    """Authoritative backend access decision for a single `drive_items` row."""

    item_row: dict
    is_owner: bool
    share_id: UUID | None = None
    member_id: UUID | None = None
    shared_root_item_id: UUID | None = None
    is_descendant: bool = False
    permissions: frozenset[str] = frozenset()


class SharingService:
    """Manages item sharing status, collaborator invitations, and access authorization."""

    def __init__(self, *, activity_hook: SharingActivityHook | None = None) -> None:
        self._activity = activity_hook or NoOpSharingActivityHook()

    # -----------------------------------------------------------------------
    # Centralized Backend Authorization
    # -----------------------------------------------------------------------

    def authorize_item_access(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
        required_permission: str | None = None,
        owner_only: bool = False,
        allow_delete_root: bool = False,
    ) -> ItemAccessContext:
        """Validates ownership or active accepted collaborator share for `item_id`."""
        item_row = self._fetch_item_with_owner(conn, item_id=item_id)
        if item_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Item tidak ditemukan.",
            )

        if item_row["owner_id"] == user_id:
            return ItemAccessContext(item_row=item_row, is_owner=True)

        # Direct active share on this item takes precedence if present.
        share_row = self._fetch_direct_accepted_share(
            conn, user_id=user_id, item_id=item_id
        )
        is_descendant = False
        if share_row is None:
            share_row = self._fetch_ancestor_accepted_share(
                conn,
                user_id=user_id,
                item_id=item_id,
                drive_id=item_row["drive_id"],
            )
            is_descendant = share_row is not None

        if share_row is None:
            # Never reveal whether a private/unshared item_id exists to unrelated users.
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Item tidak ditemukan.",
            )

        if owner_only:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Operasi ini hanya dapat dilakukan oleh Owner item.",
            )

        perms = frozenset(parse_permissions(share_row["permission"]))
        if required_permission == "delete":
            if "delete" not in perms:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Anda tidak memiliki izin hapus untuk item bersama ini.",
                )
            if not is_descendant and not allow_delete_root:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Kolaborator tidak dapat menghapus folder utama yang dibagikan. Hanya item di dalam folder bersama yang dapat dihapus.",
                )
        elif required_permission is not None and required_permission not in perms:
            if required_permission == "upload":
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Anda tidak memiliki izin unggah pada folder bersama ini.",
                )
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Anda tidak memiliki izin untuk mengakses item bersama ini.",
            )

        return ItemAccessContext(
            item_row=item_row,
            is_owner=False,
            share_id=share_row["share_id"],
            member_id=share_row["member_id"],
            shared_root_item_id=share_row["shared_root_item_id"],
            is_descendant=is_descendant,
            permissions=perms,
        )

    # -----------------------------------------------------------------------
    # Owner Sharing & Status Management
    # -----------------------------------------------------------------------

    def create_share(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        item_id: UUID,
        recipient_email: str | None = None,
        permissions: list[str] | None = None,
    ) -> ShareSummaryResponse:
        item_row = self._require_owned_item(conn, owner_id=owner_id, item_id=item_id)
        is_folder = item_row["tipe_item"] == "folder"

        cleaned_email: str | None = None
        perm_str: str | None = None
        if recipient_email is not None and recipient_email.strip():
            cleaned_email = self._validate_email(recipient_email)
            perm_str, _ = normalize_permissions(
                permissions or ["view"], is_folder=is_folder
            )

        now = datetime.now(timezone.utc)
        share_row = self._fetch_active_share_for_item(conn, item_id=item_id)
        if share_row is None:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO shares (item_id, owner_id, shared_at, is_active)
                    VALUES (%s, %s, %s, TRUE)
                    RETURNING share_id, item_id, owner_id, shared_at, is_active
                    """,
                    (item_id, owner_id, now),
                )
                share_row = cur.fetchone()
                assert share_row is not None
                cur.execute(
                    "UPDATE drive_items SET is_private = FALSE WHERE item_id = %s",
                    (item_id,),
                )
            self._activity.record_event(
                conn,
                actor_user_id=owner_id,
                item_id=item_id,
                event_type=SharingEventType.SHARE_CREATED,
                detail=item_row["nama_item"],
            )
        else:
            if item_row["is_private"]:
                with conn.cursor() as cur:
                    cur.execute(
                        "UPDATE drive_items SET is_private = FALSE WHERE item_id = %s",
                        (item_id,),
                    )

        if cleaned_email is not None and perm_str is not None:
            self._upsert_member_invitation(
                conn,
                owner_id=owner_id,
                share_row=share_row,
                item_row=item_row,
                recipient_email=cleaned_email,
                perm_str=perm_str,
                now=now,
            )

        conn.commit()
        return self.get_owner_share(
            conn, owner_id=owner_id, share_id=share_row["share_id"]
        )

    def list_owner_shares(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        item_id: UUID | None = None,
        active_only: bool = False,
    ) -> list[ShareSummaryResponse]:
        clauses = ["s.owner_id = %s"]
        params: list[object] = [owner_id]
        if item_id is not None:
            clauses.append("s.item_id = %s")
            params.append(item_id)
        if active_only:
            clauses.append("s.is_active = TRUE")

        where_sql = " AND ".join(clauses)
        with conn.cursor() as cur:
            cur.execute(
                f"""
                SELECT
                    s.share_id,
                    s.item_id,
                    s.owner_id,
                    s.shared_at,
                    s.is_active,
                    i.nama_item,
                    i.tipe_item,
                    i.is_private,
                    u.nama AS owner_name,
                    u.email AS owner_email
                FROM shares s
                JOIN drive_items i ON i.item_id = s.item_id
                JOIN users u ON u.user_id = s.owner_id
                WHERE {where_sql}
                ORDER BY s.shared_at DESC
                """,
                params,
            )
            share_rows = list(cur.fetchall())

        return [self._hydrate_share_summary(conn, row) for row in share_rows]

    def get_owner_share(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
    ) -> ShareSummaryResponse:
        row = self._fetch_owned_share_header(conn, owner_id=owner_id, share_id=share_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Data pembagian tidak ditemukan.",
            )
        return self._hydrate_share_summary(conn, row)

    def get_item_share_status(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        item_id: UUID,
    ) -> ItemShareStatusResponse:
        item_row = self._require_owned_item(conn, owner_id=owner_id, item_id=item_id)
        active = self.list_owner_shares(
            conn, owner_id=owner_id, item_id=item_id, active_only=True
        )
        return ItemShareStatusResponse(
            item_id=item_row["item_id"],
            nama_item=item_row["nama_item"],
            tipe_item=item_row["tipe_item"],
            is_private=bool(item_row["is_private"]),
            active_share=active[0] if active else None,
        )

    def revoke_share(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
    ) -> str:
        share_row = self._fetch_owned_share_header(
            conn, owner_id=owner_id, share_id=share_id
        )
        if share_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Data pembagian tidak ditemukan.",
            )
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                "UPDATE shares SET is_active = FALSE WHERE share_id = %s AND owner_id = %s",
                (share_id, owner_id),
            )
            cur.execute(
                """
                UPDATE share_members
                SET invitation_status = 'revoked',
                    responded_at = COALESCE(responded_at, %s),
                    updated_at = %s
                WHERE share_id = %s
                  AND invitation_status IN ('pending', 'accepted')
                """,
                (now, now, share_id),
            )
            cur.execute(
                "UPDATE drive_items SET is_private = TRUE WHERE item_id = %s",
                (share_row["item_id"],),
            )
        self._activity.record_event(
            conn,
            actor_user_id=owner_id,
            item_id=share_row["item_id"],
            event_type=SharingEventType.SHARE_REVOKED,
            detail=share_row["nama_item"],
        )
        conn.commit()
        return f'Akses berbagi untuk "{share_row["nama_item"]}" berhasil dicabut dan item kembali Privat.'

    def update_item_sharing_status(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        item_id: UUID,
        is_private: bool,
    ) -> ItemShareStatusResponse:
        item_row = self._require_owned_item(conn, owner_id=owner_id, item_id=item_id)
        now = datetime.now(timezone.utc)

        if is_private:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE shares
                    SET is_active = FALSE
                    WHERE item_id = %s AND owner_id = %s AND is_active = TRUE
                    RETURNING share_id
                    """,
                    (item_id, owner_id),
                )
                deactivated_ids = [r["share_id"] for r in cur.fetchall()]
                if deactivated_ids:
                    cur.execute(
                        """
                        UPDATE share_members
                        SET invitation_status = 'revoked',
                            responded_at = COALESCE(responded_at, %s),
                            updated_at = %s
                        WHERE share_id = ANY(%s)
                          AND invitation_status IN ('pending', 'accepted')
                        """,
                        (now, now, deactivated_ids),
                    )
                cur.execute(
                    "UPDATE drive_items SET is_private = TRUE WHERE item_id = %s",
                    (item_id,),
                )
        else:
            active_share = self._fetch_active_share_for_item(conn, item_id=item_id)
            with conn.cursor() as cur:
                if active_share is None:
                    cur.execute(
                        """
                        INSERT INTO shares (item_id, owner_id, shared_at, is_active)
                        VALUES (%s, %s, %s, TRUE)
                        """,
                        (item_id, owner_id, now),
                    )
                cur.execute(
                    "UPDATE drive_items SET is_private = FALSE WHERE item_id = %s",
                    (item_id,),
                )

        self._activity.record_event(
            conn,
            actor_user_id=owner_id,
            item_id=item_id,
            event_type=SharingEventType.SHARING_STATUS_CHANGED,
            detail=f"is_private={is_private}",
        )
        conn.commit()
        return self.get_item_share_status(conn, owner_id=owner_id, item_id=item_id)

    def invite_member(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
        email: str,
        permissions: list[str],
    ) -> ShareMemberResponse:
        share_row = self._fetch_owned_share_header(
            conn, owner_id=owner_id, share_id=share_id
        )
        if share_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Data pembagian tidak ditemukan.",
            )
        if not share_row["is_active"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Pembagian ini sudah dicabut. Buat pembagian baru untuk mengundang kolaborator.",
            )

        cleaned_email = self._validate_email(email)
        perm_str, _ = normalize_permissions(
            permissions, is_folder=(share_row["tipe_item"] == "folder")
        )
        now = datetime.now(timezone.utc)
        member_id = self._upsert_member_invitation(
            conn,
            owner_id=owner_id,
            share_row=share_row,
            item_row=share_row,
            recipient_email=cleaned_email,
            perm_str=perm_str,
            now=now,
        )
        conn.commit()
        return self._fetch_member_response(conn, member_id=member_id)

    def list_share_members(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
    ) -> list[ShareMemberResponse]:
        share_row = self._fetch_owned_share_header(
            conn, owner_id=owner_id, share_id=share_id
        )
        if share_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Data pembagian tidak ditemukan.",
            )
        return self._fetch_members_for_share(conn, share_id=share_id)

    def update_member_permission(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
        member_id: UUID,
        permissions: list[str],
    ) -> ShareMemberResponse:
        share_row = self._fetch_owned_share_header(
            conn, owner_id=owner_id, share_id=share_id
        )
        if share_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Data pembagian tidak ditemukan.",
            )
        if not share_row["is_active"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Pembagian ini sudah tidak aktif.",
            )

        perm_str, _ = normalize_permissions(
            permissions, is_folder=(share_row["tipe_item"] == "folder")
        )
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE share_members
                SET permission = %s,
                    updated_at = %s
                WHERE member_id = %s
                  AND share_id = %s
                  AND invitation_status IN ('pending', 'accepted')
                RETURNING member_id
                """,
                (perm_str, now, member_id, share_id),
            )
            updated = cur.fetchone()
        if updated is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Kolaborator aktif atau undangan tertunda tidak ditemukan.",
            )
        self._activity.record_event(
            conn,
            actor_user_id=owner_id,
            item_id=share_row["item_id"],
            event_type=SharingEventType.PERMISSION_UPDATED,
            detail=f"member_id={member_id};permission={perm_str}",
        )
        conn.commit()
        return self._fetch_member_response(conn, member_id=member_id)

    def remove_member(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
        member_id: UUID,
    ) -> str:
        share_row = self._fetch_owned_share_header(
            conn, owner_id=owner_id, share_id=share_id
        )
        if share_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Data pembagian tidak ditemukan.",
            )

        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE share_members
                SET invitation_status = 'revoked',
                    responded_at = COALESCE(responded_at, %s),
                    updated_at = %s
                WHERE member_id = %s AND share_id = %s
                RETURNING member_id, user_id
                """,
                (now, now, member_id, share_id),
            )
            removed = cur.fetchone()
            if removed is None:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Kolaborator tidak ditemukan pada pembagian ini.",
                )

            cur.execute(
                """
                SELECT COUNT(*) AS cnt
                FROM share_members
                WHERE share_id = %s
                  AND invitation_status IN ('pending', 'accepted')
                """,
                (share_id,),
            )
            remaining = cur.fetchone()["cnt"]
            if remaining == 0:
                cur.execute(
                    "UPDATE shares SET is_active = FALSE WHERE share_id = %s",
                    (share_id,),
                )
                cur.execute(
                    "UPDATE drive_items SET is_private = TRUE WHERE item_id = %s",
                    (share_row["item_id"],),
                )

        self._activity.record_event(
            conn,
            actor_user_id=owner_id,
            item_id=share_row["item_id"],
            event_type=SharingEventType.COLLABORATOR_REMOVED,
            detail=f"member_id={member_id}",
        )
        conn.commit()
        return "Akses kolaborator berhasil dihapus."

    # -----------------------------------------------------------------------
    # Collaborator Invitations & Shared With Me
    # -----------------------------------------------------------------------

    def list_invitations(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        status_filter: str | None = None,
    ) -> list[ReceivedInvitationResponse]:
        clauses = ["sm.user_id = %s"]
        params: list[object] = [user_id]
        if status_filter is not None and status_filter.strip():
            cleaned = status_filter.strip().lower()
            if cleaned not in _VALID_INVITATION_STATUSES:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Filter status undangan tidak valid.",
                )
            clauses.append("sm.invitation_status = %s")
            params.append(cleaned)
            if cleaned == "pending":
                clauses.append("s.is_active = TRUE")
                clauses.append("i.is_private = FALSE")

        where_sql = " AND ".join(clauses)
        with conn.cursor() as cur:
            cur.execute(
                f"""
                SELECT
                    sm.member_id,
                    sm.share_id,
                    s.item_id,
                    i.nama_item,
                    i.tipe_item,
                    COALESCE(m.mime_type, CASE WHEN i.tipe_item = 'folder' THEN 'application/vnd.google-apps.folder' ELSE 'application/octet-stream' END) AS mime_type,
                    s.owner_id,
                    owner_u.nama AS owner_name,
                    owner_u.email AS owner_email,
                    d.provider,
                    COALESCE(d.account_email, '') AS account_email,
                    sm.permission,
                    sm.invitation_status,
                    sm.invited_at,
                    sm.responded_at,
                    s.is_active AS share_is_active
                FROM share_members sm
                JOIN shares s ON s.share_id = sm.share_id
                JOIN drive_items i ON i.item_id = s.item_id
                JOIN drive_accounts d ON d.drive_id = i.drive_id
                JOIN users owner_u ON owner_u.user_id = s.owner_id
                LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                WHERE {where_sql}
                  AND COALESCE(m.is_trashed, FALSE) = FALSE
                ORDER BY sm.invited_at DESC
                """,
                params,
            )
            rows = list(cur.fetchall())

        return [self._row_to_invitation_response(r) for r in rows]

    def accept_invitation(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        member_id: UUID,
    ) -> ReceivedInvitationResponse:
        return self._respond_to_invitation(
            conn, user_id=user_id, member_id=member_id, accept=True
        )

    def reject_invitation(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        member_id: UUID,
    ) -> ReceivedInvitationResponse:
        return self._respond_to_invitation(
            conn, user_id=user_id, member_id=member_id, accept=False
        )

    def _respond_to_invitation(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        member_id: UUID,
        accept: bool,
    ) -> ReceivedInvitationResponse:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    sm.member_id,
                    sm.share_id,
                    sm.user_id,
                    sm.invitation_status,
                    s.item_id,
                    s.is_active,
                    i.is_private
                FROM share_members sm
                JOIN shares s ON s.share_id = sm.share_id
                JOIN drive_items i ON i.item_id = s.item_id
                WHERE sm.member_id = %s AND sm.user_id = %s
                """,
                (member_id, user_id),
            )
            row = cur.fetchone()

        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Undangan kolaborasi tidak ditemukan.",
            )
        if not row["is_active"] or row["is_private"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Undangan ini sudah dicabut oleh Owner atau item sudah bersifat Privat.",
            )
        if row["invitation_status"] != "pending":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f'Undangan ini sudah berstatus "{row["invitation_status"]}".',
            )

        next_status = "accepted" if accept else "rejected"
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE share_members
                SET invitation_status = %s,
                    responded_at = %s,
                    updated_at = %s
                WHERE member_id = %s AND user_id = %s
                """,
                (next_status, now, now, member_id, user_id),
            )

        self._activity.record_event(
            conn,
            actor_user_id=user_id,
            item_id=row["item_id"],
            event_type=(
                SharingEventType.INVITATION_ACCEPTED
                if accept
                else SharingEventType.INVITATION_REJECTED
            ),
            detail=f"member_id={member_id}",
        )
        conn.commit()
        return self._fetch_single_invitation(conn, user_id=user_id, member_id=member_id)

    def list_shared_with_me(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
    ) -> list[SharedWithMeItemResponse]:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    i.item_id,
                    s.share_id,
                    sm.member_id,
                    i.drive_id,
                    i.provider_item_id,
                    i.nama_item,
                    i.tipe_item,
                    COALESCE(m.mime_type, CASE WHEN i.tipe_item = 'folder' THEN 'application/vnd.google-apps.folder' ELSE 'application/octet-stream' END) AS mime_type,
                    i.ukuran_file,
                    s.owner_id,
                    owner_u.nama AS owner_name,
                    owner_u.email AS owner_email,
                    d.provider,
                    COALESCE(d.account_email, '') AS account_email,
                    s.shared_at,
                    sm.responded_at AS accepted_at,
                    sm.permission,
                    COALESCE(m.can_download, TRUE) AS can_download,
                    COALESCE(m.can_add_children, i.tipe_item = 'folder') AS can_add_children,
                    COALESCE(m.can_trash, TRUE) AS can_trash
                FROM share_members sm
                JOIN shares s ON s.share_id = sm.share_id
                JOIN drive_items i ON i.item_id = s.item_id
                JOIN drive_accounts d ON d.drive_id = i.drive_id
                JOIN users owner_u ON owner_u.user_id = s.owner_id
                LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                WHERE sm.user_id = %s
                  AND sm.invitation_status = 'accepted'
                  AND s.is_active = TRUE
                  AND i.is_private = FALSE
                  AND COALESCE(m.is_trashed, FALSE) = FALSE
                ORDER BY sm.responded_at DESC NULLS LAST, s.shared_at DESC
                """,
                (user_id,),
            )
            rows = list(cur.fetchall())

        results: list[SharedWithMeItemResponse] = []
        for r in rows:
            perms = parse_permissions(r["permission"])
            caps = build_collaborator_capabilities(
                is_folder=(r["tipe_item"] == "folder"),
                permissions=frozenset(perms),
                is_descendant=False,
                provider_can_download=bool(r["can_download"]),
                provider_can_add_children=bool(r["can_add_children"]),
                provider_can_trash=bool(r["can_trash"]),
            )
            results.append(
                SharedWithMeItemResponse(
                    item_id=r["item_id"],
                    share_id=r["share_id"],
                    member_id=r["member_id"],
                    drive_id=r["drive_id"],
                    provider_item_id=r["provider_item_id"],
                    nama_item=r["nama_item"],
                    tipe_item=r["tipe_item"],
                    mime_type=r["mime_type"],
                    ukuran_file=r["ukuran_file"],
                    owner_id=r["owner_id"],
                    owner_name=r["owner_name"],
                    owner_email=r["owner_email"],
                    provider=r["provider"],
                    account_email=r["account_email"],
                    shared_at=r["shared_at"],
                    accepted_at=r["accepted_at"],
                    permission=r["permission"],
                    permissions=perms,
                    capabilities=caps,
                )
            )
        return results

    # -----------------------------------------------------------------------
    # Internal Helpers
    # -----------------------------------------------------------------------

    def _validate_email(self, raw_email: str) -> str:
        cleaned = (raw_email or "").strip().lower()
        if not cleaned or len(cleaned) > 254 or not _EMAIL_REGEX.match(cleaned):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Format email penerima tidak valid.",
            )
        return cleaned

    def _require_owned_item(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        item_id: UUID,
    ) -> dict:
        row = self._fetch_item_with_owner(conn, item_id=item_id)
        if row is None or row["owner_id"] != owner_id:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Item tidak ditemukan.",
            )
        return row

    def _fetch_item_with_owner(
        self,
        conn: psycopg.Connection,
        *,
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
                    d.user_id AS owner_id,
                    d.provider,
                    COALESCE(d.account_email, '') AS account_email,
                    u.nama AS owner_name,
                    u.email AS owner_email,
                    COALESCE(m.mime_type, CASE WHEN i.tipe_item = 'folder' THEN 'application/vnd.google-apps.folder' ELSE 'application/octet-stream' END) AS mime_type,
                    m.provider_parent_id,
                    m.is_shared_with_me,
                    m.owned_by_me,
                    COALESCE(m.can_rename, FALSE) AS can_rename,
                    COALESCE(m.can_move, FALSE) AS can_move,
                    COALESCE(m.can_trash, FALSE) AS can_trash,
                    COALESCE(m.can_download, TRUE) AS can_download,
                    COALESCE(m.can_add_children, FALSE) AS can_add_children,
                    m.web_view_link
                FROM drive_items i
                JOIN drive_accounts d ON d.drive_id = i.drive_id
                JOIN users u ON u.user_id = d.user_id
                LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                WHERE i.item_id = %s
                  AND COALESCE(m.is_trashed, FALSE) = FALSE
                """,
                (item_id,),
            )
            return cur.fetchone()

    def _fetch_direct_accepted_share(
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
                    s.share_id,
                    sm.member_id,
                    sm.permission,
                    s.item_id AS shared_root_item_id
                FROM shares s
                JOIN drive_items i ON i.item_id = s.item_id
                JOIN share_members sm ON sm.share_id = s.share_id
                WHERE s.item_id = %s
                  AND s.is_active = TRUE
                  AND i.is_private = FALSE
                  AND sm.user_id = %s
                  AND sm.invitation_status = 'accepted'
                LIMIT 1
                """,
                (item_id, user_id),
            )
            return cur.fetchone()

    def _fetch_ancestor_accepted_share(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        item_id: UUID,
        drive_id: UUID,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                WITH RECURSIVE ancestors AS (
                    SELECT
                        i.parent_item_id AS ancestor_id,
                        1 AS depth,
                        ARRAY[i.item_id] AS visited_path
                    FROM drive_items i
                    WHERE i.item_id = %s AND i.drive_id = %s

                    UNION ALL

                    SELECT
                        p.parent_item_id AS ancestor_id,
                        anc.depth + 1 AS depth,
                        anc.visited_path || p.item_id
                    FROM ancestors anc
                    JOIN drive_items p ON p.item_id = anc.ancestor_id
                    WHERE anc.ancestor_id IS NOT NULL
                      AND anc.depth < %s
                      AND p.drive_id = %s
                      AND NOT (p.item_id = ANY(anc.visited_path))
                )
                SELECT
                    s.share_id,
                    sm.member_id,
                    sm.permission,
                    a.item_id AS shared_root_item_id,
                    anc.depth
                FROM ancestors anc
                JOIN drive_items a ON a.item_id = anc.ancestor_id
                JOIN shares s ON s.item_id = a.item_id
                JOIN share_members sm ON sm.share_id = s.share_id
                LEFT JOIN drive_item_metadata m ON m.item_id = a.item_id
                WHERE a.is_private = FALSE
                  AND s.is_active = TRUE
                  AND sm.user_id = %s
                  AND sm.invitation_status = 'accepted'
                  AND COALESCE(m.is_trashed, FALSE) = FALSE
                ORDER BY anc.depth ASC
                LIMIT 1
                """,
                (item_id, drive_id, _MAX_FOLDER_ANCESTOR_DEPTH, drive_id, user_id),
            )
            return cur.fetchone()

    def _fetch_active_share_for_item(
        self,
        conn: psycopg.Connection,
        *,
        item_id: UUID,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT share_id, item_id, owner_id, shared_at, is_active
                FROM shares
                WHERE item_id = %s AND is_active = TRUE
                LIMIT 1
                """,
                (item_id,),
            )
            return cur.fetchone()

    def _fetch_owned_share_header(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_id: UUID,
    ) -> dict | None:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    s.share_id,
                    s.item_id,
                    s.owner_id,
                    s.shared_at,
                    s.is_active,
                    i.nama_item,
                    i.tipe_item,
                    i.is_private,
                    u.nama AS owner_name,
                    u.email AS owner_email
                FROM shares s
                JOIN drive_items i ON i.item_id = s.item_id
                JOIN users u ON u.user_id = s.owner_id
                WHERE s.share_id = %s AND s.owner_id = %s
                """,
                (share_id, owner_id),
            )
            return cur.fetchone()

    def _upsert_member_invitation(
        self,
        conn: psycopg.Connection,
        *,
        owner_id: UUID,
        share_row: dict,
        item_row: dict,
        recipient_email: str,
        perm_str: str,
        now: datetime,
    ) -> UUID:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT user_id, nama, email
                FROM users
                WHERE LOWER(email) = %s
                LIMIT 1
                """,
                (recipient_email,),
            )
            recipient = cur.fetchone()

        if recipient is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Pengguna dengan email tersebut belum terdaftar di Multi Drive.",
            )
        if recipient["user_id"] == owner_id:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Anda tidak dapat mengundang diri sendiri sebagai kolaborator.",
            )

        share_id: UUID = share_row["share_id"]
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT member_id, invitation_status
                FROM share_members
                WHERE share_id = %s AND user_id = %s
                """,
                (share_id, recipient["user_id"]),
            )
            existing = cur.fetchone()

            if existing is not None:
                if existing["invitation_status"] in ("pending", "accepted"):
                    raise HTTPException(
                        status_code=status.HTTP_409_CONFLICT,
                        detail="Pengguna ini sudah diundang atau sudah memiliki akses pada pembagian ini.",
                    )
                cur.execute(
                    """
                    UPDATE share_members
                    SET permission = %s,
                        invitation_status = 'pending',
                        invited_at = %s,
                        responded_at = NULL,
                        updated_at = %s
                    WHERE member_id = %s
                    RETURNING member_id
                    """,
                    (perm_str, now, now, existing["member_id"]),
                )
                member_id = cur.fetchone()["member_id"]
            else:
                cur.execute(
                    """
                    INSERT INTO share_members (
                        share_id,
                        user_id,
                        permission,
                        invited_at,
                        invitation_status,
                        responded_at,
                        updated_at
                    )
                    VALUES (%s, %s, %s, %s, 'pending', NULL, %s)
                    RETURNING member_id
                    """,
                    (share_id, recipient["user_id"], perm_str, now, now),
                )
                member_id = cur.fetchone()["member_id"]

        self._activity.record_event(
            conn,
            actor_user_id=owner_id,
            item_id=item_row["item_id"],
            event_type=SharingEventType.COLLABORATOR_INVITED,
            detail=f"recipient={recipient_email};permission={perm_str}",
        )
        return member_id

    def _fetch_members_for_share(
        self,
        conn: psycopg.Connection,
        *,
        share_id: UUID,
    ) -> list[ShareMemberResponse]:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    sm.member_id,
                    sm.share_id,
                    sm.user_id,
                    u.nama,
                    u.email,
                    sm.permission,
                    sm.invitation_status,
                    sm.invited_at,
                    sm.responded_at,
                    sm.updated_at
                FROM share_members sm
                JOIN users u ON u.user_id = sm.user_id
                WHERE sm.share_id = %s
                ORDER BY sm.invited_at DESC
                """,
                (share_id,),
            )
            rows = list(cur.fetchall())
        return [self._row_to_member_response(r) for r in rows]

    def _fetch_member_response(
        self,
        conn: psycopg.Connection,
        *,
        member_id: UUID,
    ) -> ShareMemberResponse:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    sm.member_id,
                    sm.share_id,
                    sm.user_id,
                    u.nama,
                    u.email,
                    sm.permission,
                    sm.invitation_status,
                    sm.invited_at,
                    sm.responded_at,
                    sm.updated_at
                FROM share_members sm
                JOIN users u ON u.user_id = sm.user_id
                WHERE sm.member_id = %s
                """,
                (member_id,),
            )
            row = cur.fetchone()
        assert row is not None
        return self._row_to_member_response(row)

    def _fetch_single_invitation(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        member_id: UUID,
    ) -> ReceivedInvitationResponse:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    sm.member_id,
                    sm.share_id,
                    s.item_id,
                    i.nama_item,
                    i.tipe_item,
                    COALESCE(m.mime_type, CASE WHEN i.tipe_item = 'folder' THEN 'application/vnd.google-apps.folder' ELSE 'application/octet-stream' END) AS mime_type,
                    s.owner_id,
                    owner_u.nama AS owner_name,
                    owner_u.email AS owner_email,
                    d.provider,
                    COALESCE(d.account_email, '') AS account_email,
                    sm.permission,
                    sm.invitation_status,
                    sm.invited_at,
                    sm.responded_at,
                    s.is_active AS share_is_active
                FROM share_members sm
                JOIN shares s ON s.share_id = sm.share_id
                JOIN drive_items i ON i.item_id = s.item_id
                JOIN drive_accounts d ON d.drive_id = i.drive_id
                JOIN users owner_u ON owner_u.user_id = s.owner_id
                LEFT JOIN drive_item_metadata m ON m.item_id = i.item_id
                WHERE sm.member_id = %s AND sm.user_id = %s
                """,
                (member_id, user_id),
            )
            row = cur.fetchone()
        assert row is not None
        return self._row_to_invitation_response(row)

    def _hydrate_share_summary(
        self,
        conn: psycopg.Connection,
        row: dict,
    ) -> ShareSummaryResponse:
        members = self._fetch_members_for_share(conn, share_id=row["share_id"])
        return ShareSummaryResponse(
            share_id=row["share_id"],
            item_id=row["item_id"],
            nama_item=row["nama_item"],
            tipe_item=row["tipe_item"],
            owner_id=row["owner_id"],
            owner_name=row["owner_name"],
            owner_email=row["owner_email"],
            is_private=bool(row["is_private"]),
            is_active=bool(row["is_active"]),
            shared_at=row["shared_at"],
            members=members,
        )

    @staticmethod
    def _row_to_member_response(row: dict) -> ShareMemberResponse:
        return ShareMemberResponse(
            member_id=row["member_id"],
            share_id=row["share_id"],
            user_id=row["user_id"],
            nama=row["nama"],
            email=row["email"],
            permission=row["permission"],
            permissions=parse_permissions(row["permission"]),
            invitation_status=row["invitation_status"],
            invited_at=row["invited_at"],
            responded_at=row["responded_at"],
            updated_at=row["updated_at"],
        )

    @staticmethod
    def _row_to_invitation_response(row: dict) -> ReceivedInvitationResponse:
        return ReceivedInvitationResponse(
            member_id=row["member_id"],
            share_id=row["share_id"],
            item_id=row["item_id"],
            nama_item=row["nama_item"],
            tipe_item=row["tipe_item"],
            mime_type=row["mime_type"],
            owner_id=row["owner_id"],
            owner_name=row["owner_name"],
            owner_email=row["owner_email"],
            provider=row["provider"],
            account_email=row["account_email"],
            permission=row["permission"],
            permissions=parse_permissions(row["permission"]),
            invitation_status=row["invitation_status"],
            invited_at=row["invited_at"],
            responded_at=row["responded_at"],
            share_is_active=bool(row["share_is_active"]),
        )
