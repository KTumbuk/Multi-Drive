"""Guest Download Link management & atomic claim/download service (Milestone 7).

Core invariants enforced in PostgreSQL & FastAPI:
- Only the file Owner (`drive_accounts.user_id == owner_user_id`) may create,
  list, view logs for, or revoke Guest download links. Collaborators cannot.
- Folders cannot be shared via Guest download links.
- Public link tokens (`download_links.token`) and Guest claim credentials
  (`guest_download_logs.claim_token_hash`) are stored strictly as SHA-256 hex
  digests; raw tokens are never stored in PostgreSQL or activity logs.
- `download_links.batas_unduhan` limits ACCEPTED Guest claims
  (`download_links.jumlah_unduhan`), NEVER page visits, previews, or repeated
  downloads through an already-accepted claim.
- Concurrent claims are serialized with `SELECT ... FOR UPDATE OF dl` plus an
  atomic conditional `UPDATE`, and `idempotency_key` is checked BEFORE
  rejecting an exhausted link so retries after winning the final slot succeed.
- Revoking a link immediately blocks both new claims and downloads from
  previously accepted claims.
"""

from __future__ import annotations

import logging
from collections.abc import Iterator
from datetime import datetime, timezone
from uuid import UUID

import psycopg
from fastapi import HTTPException, status

from ..db import DatabasePool
from ..providers.google_drive_adapter import RemoteDownloadStream
from ..schemas import (
    CreateGuestLinkResponse,
    GuestClaimLogItemResponse,
    GuestClaimLogListResponse,
    GuestClaimResponse,
    GuestDownloadEventResponse,
    GuestLinkListResponse,
    GuestLinkSummaryResponse,
    PublicGuestLinkInfoResponse,
)
from ..security import generate_guest_token, hash_guest_token
from .activity_service import ActivityService
from .file_manager_service import FileManagerService

logger = logging.getLogger("multidrive.guest_links")

GUEST_CLAIM_COOKIE_NAME = "multidrive_guest_claim"


def _compute_owner_link_status(row: dict) -> str:
    if not bool(row["is_active"]):
        return "revoked"
    if bool(row.get("is_trashed")):
        return "file_unavailable"
    if int(row["jumlah_unduhan"]) >= int(row["batas_unduhan"]):
        return "exhausted"
    return "active"


def _summary_from_row(row: dict) -> GuestLinkSummaryResponse:
    batas = int(row["batas_unduhan"])
    jumlah = int(row["jumlah_unduhan"])
    return GuestLinkSummaryResponse(
        link_id=row["link_id"],
        item_id=row["item_id"],
        nama_item=row["nama_item"],
        tipe_item=row["tipe_item"],
        mime_type=row.get("mime_type"),
        ukuran_file=row.get("ukuran_file"),
        account_email=row.get("account_email"),
        batas_unduhan=batas,
        jumlah_unduhan=jumlah,
        remaining_claims=max(0, batas - jumlah),
        is_active=bool(row["is_active"]),
        status=_compute_owner_link_status(row),  # type: ignore[arg-type]
        created_at=row["created_at"],
        revoked_at=row.get("revoked_at"),
        total_download_events=int(row.get("total_download_events") or 0),
    )


class GuestLinkService:
    """Coordinates Owner Guest link lifecycle and public Guest claim/download flows."""

    def __init__(
        self,
        *,
        db_pool: DatabasePool,
        file_manager_service: FileManagerService,
        activity_service: ActivityService,
        public_base_url: str | None = None,
    ) -> None:
        self._db_pool = db_pool
        self._file_manager = file_manager_service
        self._activity = activity_service
        self._public_base_url = (public_base_url or "").strip().rstrip("/") or None

    def _resolve_public_base(self, fallback_base_url: str) -> str:
        if self._public_base_url:
            return self._public_base_url
        return fallback_base_url.strip().rstrip("/")

    # -----------------------------------------------------------------------
    # Owner Protected Operations
    # -----------------------------------------------------------------------

    def create_guest_link(
        self,
        conn: psycopg.Connection,
        *,
        owner_user_id: UUID,
        item_id: UUID,
        batas_unduhan: int,
        fallback_base_url: str,
    ) -> CreateGuestLinkResponse:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    di.item_id,
                    di.nama_item,
                    di.tipe_item,
                    COALESCE(dim.mime_type, 'application/octet-stream') AS mime_type,
                    di.ukuran_file,
                    COALESCE(dim.is_trashed, FALSE) AS is_trashed,
                    da.user_id AS owner_id,
                    da.account_email,
                    COALESCE(das.connection_status, 'connected') AS connection_status
                FROM drive_items di
                JOIN drive_accounts da ON da.drive_id = di.drive_id
                LEFT JOIN drive_account_states das ON das.drive_id = da.drive_id
                LEFT JOIN drive_item_metadata dim ON dim.item_id = di.item_id
                WHERE di.item_id = %s
                  AND da.user_id = %s
                """,
                (item_id, owner_user_id),
            )
            item_row = cur.fetchone()

        if item_row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="File tidak ditemukan atau hanya pemilik file yang dapat membuat tautan Guest.",
            )
        if bool(item_row["is_trashed"]):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="File yang berada di Sampah tidak dapat dibagikan melalui tautan Guest.",
            )
        if item_row["tipe_item"] == "folder":
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Tautan unduhan Guest hanya dapat dibuat untuk file, bukan folder.",
            )

        raw_token = generate_guest_token()
        token_hash = hash_guest_token(raw_token)
        now = datetime.now(timezone.utc)

        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO download_links (
                    item_id,
                    owner_id,
                    token,
                    batas_unduhan,
                    jumlah_unduhan,
                    is_active,
                    created_at
                )
                VALUES (%s, %s, %s, %s, 0, TRUE, %s)
                RETURNING link_id, created_at
                """,
                (item_id, owner_user_id, token_hash, batas_unduhan, now),
            )
            inserted = cur.fetchone()
            assert inserted is not None

        self._activity.record_activity(
            conn,
            user_id=owner_user_id,
            item_id=item_id,
            aktivitas="guest_link_created",
            detail={
                "item_name": item_row["nama_item"],
                "item_type": item_row["tipe_item"],
                "account_email": item_row["account_email"] or "",
                "batas_unduhan": batas_unduhan,
            },
            commit=False,
        )
        conn.commit()

        base = self._resolve_public_base(fallback_base_url)
        public_url = f"{base}/guest/{raw_token}"

        return CreateGuestLinkResponse(
            link_id=inserted["link_id"],
            item_id=item_row["item_id"],
            nama_item=item_row["nama_item"],
            tipe_item=item_row["tipe_item"],
            mime_type=item_row.get("mime_type"),
            ukuran_file=item_row.get("ukuran_file"),
            account_email=item_row.get("account_email"),
            batas_unduhan=batas_unduhan,
            jumlah_unduhan=0,
            remaining_claims=batas_unduhan,
            is_active=True,
            status="active",
            created_at=inserted["created_at"],
            revoked_at=None,
            total_download_events=0,
            public_url=public_url,
        )

    def list_owner_links(
        self,
        conn: psycopg.Connection,
        *,
        owner_user_id: UUID,
        item_id: UUID | None = None,
    ) -> GuestLinkListResponse:
        clauses = ["dl.owner_id = %s", "da.user_id = %s"]
        params: list[object] = [owner_user_id, owner_user_id]
        if item_id is not None:
            clauses.append("dl.item_id = %s")
            params.append(item_id)
        where_sql = " AND ".join(clauses)

        with conn.cursor() as cur:
            cur.execute(
                f"""
                SELECT
                    dl.link_id,
                    dl.item_id,
                    di.nama_item,
                    di.tipe_item,
                    COALESCE(dim.mime_type, 'application/octet-stream') AS mime_type,
                    di.ukuran_file,
                    COALESCE(dim.is_trashed, FALSE) AS is_trashed,
                    da.account_email,
                    dl.batas_unduhan,
                    dl.jumlah_unduhan,
                    dl.is_active,
                    dl.created_at,
                    dl.revoked_at,
                    COALESCE(ev.total_events, 0) AS total_download_events
                FROM download_links dl
                JOIN drive_items di ON di.item_id = dl.item_id
                JOIN drive_accounts da ON da.drive_id = di.drive_id
                LEFT JOIN drive_item_metadata dim ON dim.item_id = di.item_id
                LEFT JOIN (
                    SELECT link_id, COUNT(*) AS total_events
                    FROM guest_download_events
                    GROUP BY link_id
                ) ev ON ev.link_id = dl.link_id
                WHERE {where_sql}
                ORDER BY dl.created_at DESC, dl.link_id DESC
                """,
                params,
            )
            rows = list(cur.fetchall())

        items = [_summary_from_row(row) for row in rows]
        return GuestLinkListResponse(items=items, total=len(items))

    def get_owner_link(
        self,
        conn: psycopg.Connection,
        *,
        owner_user_id: UUID,
        link_id: UUID,
    ) -> GuestLinkSummaryResponse:
        row = self._fetch_owned_link_row(conn, owner_user_id=owner_user_id, link_id=link_id)
        return _summary_from_row(row)

    def list_link_logs(
        self,
        conn: psycopg.Connection,
        *,
        owner_user_id: UUID,
        link_id: UUID,
        limit: int = 25,
        offset: int = 0,
    ) -> GuestClaimLogListResponse:
        link_row = self._fetch_owned_link_row(
            conn, owner_user_id=owner_user_id, link_id=link_id
        )
        link_summary = _summary_from_row(link_row)

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT COUNT(*) AS total
                FROM guest_download_logs
                WHERE link_id = %s
                """,
                (link_id,),
            )
            total = int(cur.fetchone()["total"])

            cur.execute(
                """
                SELECT
                    log_id,
                    link_id,
                    nama_guest,
                    downloaded_at,
                    status,
                    download_count,
                    last_downloaded_at,
                    failure_reason
                FROM guest_download_logs
                WHERE link_id = %s
                ORDER BY downloaded_at DESC, log_id DESC
                LIMIT %s OFFSET %s
                """,
                (link_id, limit, offset),
            )
            log_rows = list(cur.fetchall())

            events_by_log: dict[UUID, list[GuestDownloadEventResponse]] = {}
            if log_rows:
                log_ids = [r["log_id"] for r in log_rows]
                cur.execute(
                    """
                    SELECT event_id, log_id, event_status, attempted_at, detail
                    FROM guest_download_events
                    WHERE log_id = ANY(%s)
                    ORDER BY attempted_at DESC, event_id DESC
                    """,
                    (log_ids,),
                )
                for ev in cur.fetchall():
                    events_by_log.setdefault(ev["log_id"], []).append(
                        GuestDownloadEventResponse(
                            event_id=ev["event_id"],
                            event_status=ev["event_status"],
                            attempted_at=ev["attempted_at"],
                            detail=ev.get("detail"),
                        )
                    )

        items = [
            GuestClaimLogItemResponse(
                log_id=r["log_id"],
                link_id=r["link_id"],
                nama_guest=r["nama_guest"],
                claimed_at=r["downloaded_at"],
                status=r["status"],
                download_count=int(r["download_count"] or 0),
                last_downloaded_at=r.get("last_downloaded_at"),
                failure_reason=r.get("failure_reason"),
                download_events=events_by_log.get(r["log_id"], [])[:10],
            )
            for r in log_rows
        ]
        return GuestClaimLogListResponse(
            link=link_summary,
            items=items,
            total=total,
            limit=limit,
            offset=offset,
            has_more=(offset + len(items)) < total,
        )

    def revoke_guest_link(
        self,
        conn: psycopg.Connection,
        *,
        owner_user_id: UUID,
        link_id: UUID,
    ) -> GuestLinkSummaryResponse:
        existing = self._fetch_owned_link_row(
            conn, owner_user_id=owner_user_id, link_id=link_id
        )
        was_active = bool(existing["is_active"])

        if was_active:
            now = datetime.now(timezone.utc)
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE download_links
                    SET is_active = FALSE,
                        revoked_at = COALESCE(revoked_at, %s)
                    WHERE link_id = %s
                      AND owner_id = %s
                    """,
                    (now, link_id, owner_user_id),
                )
            self._activity.record_activity(
                conn,
                user_id=owner_user_id,
                item_id=existing["item_id"],
                aktivitas="guest_link_revoked",
                detail={
                    "item_name": existing["nama_item"],
                    "item_type": existing["tipe_item"],
                    "account_email": existing.get("account_email") or "",
                },
                commit=False,
            )
            conn.commit()

        refreshed = self._fetch_owned_link_row(
            conn, owner_user_id=owner_user_id, link_id=link_id
        )
        return _summary_from_row(refreshed)

    # -----------------------------------------------------------------------
    # Public Guest Operations
    # -----------------------------------------------------------------------

    def inspect_public_link(
        self,
        conn: psycopg.Connection,
        *,
        raw_token: str,
    ) -> PublicGuestLinkInfoResponse:
        """Strictly read-only link inspection. Never consumes any claim slot."""
        cleaned_token = raw_token.strip()
        if not cleaned_token:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Tautan unduhan Guest tidak ditemukan.",
            )
        token_hash = hash_guest_token(cleaned_token)
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    dl.link_id,
                    dl.batas_unduhan,
                    dl.jumlah_unduhan,
                    dl.is_active,
                    di.nama_item,
                    di.tipe_item,
                    COALESCE(dim.mime_type, 'application/octet-stream') AS mime_type,
                    di.ukuran_file,
                    COALESCE(dim.is_trashed, FALSE) AS is_trashed,
                    COALESCE(das.connection_status, 'connected') AS connection_status
                FROM download_links dl
                JOIN drive_items di ON di.item_id = dl.item_id
                JOIN drive_accounts da ON da.drive_id = di.drive_id
                LEFT JOIN drive_account_states das ON das.drive_id = da.drive_id
                LEFT JOIN drive_item_metadata dim ON dim.item_id = di.item_id
                WHERE dl.token = %s
                """,
                (token_hash,),
            )
            row = cur.fetchone()

        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Tautan unduhan Guest tidak ditemukan atau tidak valid.",
            )

        batas = int(row["batas_unduhan"])
        jumlah = int(row["jumlah_unduhan"])
        remaining = max(0, batas - jumlah)

        if not bool(row["is_active"]):
            return PublicGuestLinkInfoResponse(
                link_status="revoked",
                can_claim=False,
                file_name=row["nama_item"],
                mime_type=row.get("mime_type"),
                file_size_bytes=row.get("ukuran_file"),
                remaining_claims=0,
                batas_unduhan=batas,
                jumlah_unduhan=jumlah,
                message="Tautan unduhan ini telah dicabut oleh pemilik file.",
            )

        if (
            bool(row["is_trashed"])
            or row["tipe_item"] == "folder"
            or row["connection_status"] != "connected"
        ):
            return PublicGuestLinkInfoResponse(
                link_status="file_unavailable",
                can_claim=False,
                file_name=row["nama_item"],
                mime_type=row.get("mime_type"),
                file_size_bytes=row.get("ukuran_file"),
                remaining_claims=remaining,
                batas_unduhan=batas,
                jumlah_unduhan=jumlah,
                message="File untuk tautan ini sudah tidak tersedia.",
            )

        if remaining <= 0:
            return PublicGuestLinkInfoResponse(
                link_status="exhausted",
                can_claim=False,
                file_name=row["nama_item"],
                mime_type=row.get("mime_type"),
                file_size_bytes=row.get("ukuran_file"),
                remaining_claims=0,
                batas_unduhan=batas,
                jumlah_unduhan=jumlah,
                message="Batas klaim akses untuk tautan ini telah habis.",
            )

        return PublicGuestLinkInfoResponse(
            link_status="available",
            can_claim=True,
            file_name=row["nama_item"],
            mime_type=row.get("mime_type"),
            file_size_bytes=row.get("ukuran_file"),
            remaining_claims=remaining,
            batas_unduhan=batas,
            jumlah_unduhan=jumlah,
            message="Masukkan nama Anda lalu kirim formulir klaim untuk mengunduh file.",
        )

    def submit_guest_claim(
        self,
        conn: psycopg.Connection,
        *,
        raw_token: str,
        nama_guest: str,
        idempotency_key: str,
    ) -> tuple[GuestClaimResponse, str]:
        """Atomically validates and claims a Guest download slot (or replays an idempotent claim)."""
        cleaned_token = raw_token.strip()
        if not cleaned_token:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Tautan unduhan Guest tidak ditemukan.",
            )
        token_hash = hash_guest_token(cleaned_token)
        download_url = f"/api/v1/public/guest-links/{cleaned_token}/download"

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    dl.link_id,
                    dl.item_id,
                    dl.batas_unduhan,
                    dl.jumlah_unduhan,
                    dl.is_active,
                    di.nama_item,
                    di.tipe_item,
                    COALESCE(dim.is_trashed, FALSE) AS is_trashed,
                    COALESCE(das.connection_status, 'connected') AS connection_status
                FROM download_links dl
                JOIN drive_items di ON di.item_id = dl.item_id
                JOIN drive_accounts da ON da.drive_id = di.drive_id
                LEFT JOIN drive_account_states das ON das.drive_id = da.drive_id
                LEFT JOIN drive_item_metadata dim ON dim.item_id = di.item_id
                WHERE dl.token = %s
                FOR UPDATE OF dl
                """,
                (token_hash,),
            )
            dl = cur.fetchone()

            if dl is None:
                conn.rollback()
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Tautan unduhan Guest tidak ditemukan.",
                )

            if not bool(dl["is_active"]):
                conn.rollback()
                raise HTTPException(
                    status_code=status.HTTP_410_GONE,
                    detail="Tautan unduhan ini telah dicabut oleh pemilik file.",
                )

            if (
                bool(dl["is_trashed"])
                or dl["tipe_item"] == "folder"
                or dl["connection_status"] != "connected"
            ):
                conn.rollback()
                raise HTTPException(
                    status_code=status.HTTP_410_GONE,
                    detail="File untuk tautan ini sudah tidak tersedia.",
                )

            # Check idempotency_key BEFORE exhaustion so a retry after winning the
            # final slot cleanly returns the original accepted claim.
            cur.execute(
                """
                SELECT log_id, nama_guest, downloaded_at
                FROM guest_download_logs
                WHERE link_id = %s
                  AND idempotency_key = %s
                  AND status = 'claimed'
                """,
                (dl["link_id"], idempotency_key),
            )
            existing_claim = cur.fetchone()
            if existing_claim is not None:
                raw_claim_token = generate_guest_token()
                claim_hash = hash_guest_token(raw_claim_token)
                cur.execute(
                    """
                    UPDATE guest_download_logs
                    SET claim_token_hash = %s
                    WHERE log_id = %s
                    """,
                    (claim_hash, existing_claim["log_id"]),
                )
                conn.commit()
                remaining = max(0, int(dl["batas_unduhan"]) - int(dl["jumlah_unduhan"]))
                return (
                    GuestClaimResponse(
                        log_id=existing_claim["log_id"],
                        nama_guest=existing_claim["nama_guest"],
                        claimed_at=existing_claim["downloaded_at"],
                        idempotent_replay=True,
                        remaining_claims=remaining,
                        download_url=download_url,
                        claim_token=raw_claim_token,
                        message="Klaim Anda sudah tercatat sebelumnya. File siap diunduh.",
                    ),
                    raw_claim_token,
                )

            if int(dl["jumlah_unduhan"]) >= int(dl["batas_unduhan"]):
                conn.rollback()
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="Batas klaim akses untuk tautan ini telah habis.",
                )

            cur.execute(
                """
                UPDATE download_links
                SET jumlah_unduhan = jumlah_unduhan + 1
                WHERE link_id = %s
                  AND is_active = TRUE
                  AND jumlah_unduhan < batas_unduhan
                RETURNING jumlah_unduhan, batas_unduhan
                """,
                (dl["link_id"],),
            )
            updated = cur.fetchone()
            if updated is None:
                conn.rollback()
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="Batas klaim akses untuk tautan ini telah habis.",
                )

            raw_claim_token = generate_guest_token()
            claim_hash = hash_guest_token(raw_claim_token)
            now = datetime.now(timezone.utc)
            cur.execute(
                """
                INSERT INTO guest_download_logs (
                    link_id,
                    nama_guest,
                    downloaded_at,
                    status,
                    idempotency_key,
                    claim_token_hash,
                    download_count
                )
                VALUES (%s, %s, %s, 'claimed', %s, %s, 0)
                RETURNING log_id, downloaded_at
                """,
                (dl["link_id"], nama_guest, now, idempotency_key, claim_hash),
            )
            log_row = cur.fetchone()
            assert log_row is not None
            conn.commit()

        remaining = max(0, int(updated["batas_unduhan"]) - int(updated["jumlah_unduhan"]))
        return (
            GuestClaimResponse(
                log_id=log_row["log_id"],
                nama_guest=nama_guest,
                claimed_at=log_row["downloaded_at"],
                idempotent_replay=False,
                remaining_claims=remaining,
                download_url=download_url,
                claim_token=raw_claim_token,
                message="Klaim berhasil. File siap diunduh.",
            ),
            raw_claim_token,
        )

    def prepare_guest_download(
        self,
        conn: psycopg.Connection,
        *,
        raw_token: str,
        raw_claim_token: str | None,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        """Authorizes a Guest download against an active link + accepted claim and streams bytes."""
        if not raw_claim_token or not raw_claim_token.strip():
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Anda harus mengirimkan formulir klaim terlebih dahulu sebelum mengunduh file.",
            )

        cleaned_token = raw_token.strip()
        if not cleaned_token:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Tautan unduhan Guest tidak ditemukan.",
            )

        token_hash = hash_guest_token(cleaned_token)
        claim_hash = hash_guest_token(raw_claim_token.strip())

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    dl.link_id,
                    dl.is_active,
                    di.item_id,
                    di.drive_id,
                    di.provider_item_id,
                    di.nama_item,
                    di.tipe_item,
                    COALESCE(dim.mime_type, 'application/octet-stream') AS mime_type,
                    di.ukuran_file,
                    COALESCE(dim.is_trashed, FALSE) AS is_trashed
                FROM download_links dl
                JOIN drive_items di ON di.item_id = dl.item_id
                LEFT JOIN drive_item_metadata dim ON dim.item_id = di.item_id
                WHERE dl.token = %s
                """,
                (token_hash,),
            )
            dl = cur.fetchone()

        if dl is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Tautan unduhan Guest tidak ditemukan.",
            )

        if not bool(dl["is_active"]):
            raise HTTPException(
                status_code=status.HTTP_410_GONE,
                detail="Tautan unduhan ini telah dicabut oleh pemilik file.",
            )

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT log_id, status
                FROM guest_download_logs
                WHERE link_id = %s
                  AND claim_token_hash = %s
                """,
                (dl["link_id"], claim_hash),
            )
            claim_log = cur.fetchone()

        if claim_log is None or claim_log["status"] != "claimed":
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Klaim unduhan tidak valid atau tidak cocok dengan tautan ini.",
            )

        if bool(dl["is_trashed"]) or dl["tipe_item"] == "folder":
            raise HTTPException(
                status_code=status.HTTP_410_GONE,
                detail="File sudah tidak tersedia untuk diunduh.",
            )

        log_id: UUID = claim_log["log_id"]
        link_id: UUID = dl["link_id"]
        self._record_download_event(
            conn,
            log_id=log_id,
            link_id=link_id,
            event_status="download_started",
            detail=None,
            commit=True,
        )

        try:
            stream = self._file_manager.open_download_stream_for_guest(
                conn,
                item_row=dl,
                export_mime_type=export_mime_type,
            )
        except HTTPException as exc:
            self._mark_download_failed(
                conn,
                log_id=log_id,
                link_id=link_id,
                reason=str(exc.detail),
            )
            raise
        except Exception as exc:
            self._mark_download_failed(
                conn,
                log_id=log_id,
                link_id=link_id,
                reason=f"Gagal membuka aliran unduhan ({type(exc).__name__}).",
            )
            raise

        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE guest_download_logs
                SET download_count = download_count + 1,
                    last_downloaded_at = %s,
                    failure_reason = NULL
                WHERE log_id = %s
                """,
                (now, log_id),
            )
        conn.commit()

        wrapped_chunks = self._wrap_stream_with_completion_audit(
            stream.chunks,
            log_id=log_id,
            link_id=link_id,
        )
        return RemoteDownloadStream(
            filename=stream.filename,
            content_type=stream.content_type,
            content_length=stream.content_length,
            chunks=wrapped_chunks,
        )

    # -----------------------------------------------------------------------
    # Internal Helpers
    # -----------------------------------------------------------------------

    def _fetch_owned_link_row(
        self,
        conn: psycopg.Connection,
        *,
        owner_user_id: UUID,
        link_id: UUID,
    ) -> dict:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    dl.link_id,
                    dl.item_id,
                    di.nama_item,
                    di.tipe_item,
                    COALESCE(dim.mime_type, 'application/octet-stream') AS mime_type,
                    di.ukuran_file,
                    COALESCE(dim.is_trashed, FALSE) AS is_trashed,
                    da.account_email,
                    dl.batas_unduhan,
                    dl.jumlah_unduhan,
                    dl.is_active,
                    dl.created_at,
                    dl.revoked_at,
                    COALESCE(ev.total_events, 0) AS total_download_events
                FROM download_links dl
                JOIN drive_items di ON di.item_id = dl.item_id
                JOIN drive_accounts da ON da.drive_id = di.drive_id
                LEFT JOIN drive_item_metadata dim ON dim.item_id = di.item_id
                LEFT JOIN (
                    SELECT link_id, COUNT(*) AS total_events
                    FROM guest_download_events
                    GROUP BY link_id
                ) ev ON ev.link_id = dl.link_id
                WHERE dl.link_id = %s
                  AND dl.owner_id = %s
                  AND da.user_id = %s
                """,
                (link_id, owner_user_id, owner_user_id),
            )
            row = cur.fetchone()
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Tautan unduhan Guest tidak ditemukan.",
            )
        return row

    @staticmethod
    def _record_download_event(
        conn: psycopg.Connection,
        *,
        log_id: UUID,
        link_id: UUID,
        event_status: str,
        detail: str | None,
        commit: bool,
    ) -> None:
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO guest_download_events (log_id, link_id, event_status, detail)
                VALUES (%s, %s, %s, %s)
                """,
                (log_id, link_id, event_status, (detail or "")[:300] or None),
            )
        if commit:
            conn.commit()

    def _mark_download_failed(
        self,
        conn: psycopg.Connection,
        *,
        log_id: UUID,
        link_id: UUID,
        reason: str,
    ) -> None:
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE guest_download_logs
                    SET failure_reason = %s
                    WHERE log_id = %s
                    """,
                    (reason[:300], log_id),
                )
            self._record_download_event(
                conn,
                log_id=log_id,
                link_id=link_id,
                event_status="download_failed",
                detail=reason,
                commit=True,
            )
        except Exception:
            try:
                conn.rollback()
            except Exception:
                pass

    def _wrap_stream_with_completion_audit(
        self,
        chunks: Iterator[bytes],
        *,
        log_id: UUID,
        link_id: UUID,
    ) -> Iterator[bytes]:
        try:
            for chunk in chunks:
                yield chunk
        except Exception as exc:
            try:
                with self._db_pool.connection() as audit_conn:
                    self._mark_download_failed(
                        audit_conn,
                        log_id=log_id,
                        link_id=link_id,
                        reason=f"Unduhan terputus ({type(exc).__name__}).",
                    )
            except Exception:
                pass
            raise
        else:
            try:
                with self._db_pool.connection() as audit_conn:
                    self._record_download_event(
                        audit_conn,
                        log_id=log_id,
                        link_id=link_id,
                        event_status="download_completed",
                        detail=None,
                        commit=True,
                    )
            except Exception:
                pass
