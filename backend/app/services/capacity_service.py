"""Per-drive Storage Capacity Dashboard service (Milestone 6).

Product & accuracy invariants:
- Strictly per-account capacity visibility; NEVER presents connected drives as
  one physically pooled storage volume.
- Every query and refresh is strictly scoped to `drive_accounts.user_id == auth.user_id`.
- Validates provider quota numbers honestly: missing, negative, zero-total, or
  inconsistent (`used > total`) values are NEVER silently clamped or shown as 0.
- When a live provider refresh fails (network, rate limit, expired auth), the
  last known valid `kapasitas_total` & `kapasitas_terpakai` are preserved and
  marked stale with a safe Indonesian error message.
- Uses bounded concurrency (`max_workers=4`) for multi-account refresh.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timedelta, timezone
from uuid import UUID

import psycopg
from fastapi import HTTPException, status

from ..db import DatabasePool
from ..providers.google_drive_adapter import CloudDriveProviderAdapter, ProviderAdapterError
from ..schemas import (
    CapacityDashboardResponse,
    CapacityInformationalSummaryResponse,
    DriveCapacityItemResponse,
)
from .file_manager_service import FileManagerService

QUOTA_STALE_AFTER_SECONDS = 900  # 15 minutes
_MAX_CONCURRENT_QUOTA_REFRESH = 4

_PROVIDER_LABELS: dict[str, str] = {
    "google_drive": "Google Drive",
    "dropbox": "Dropbox",
    "onedrive": "Microsoft OneDrive",
}

_NO_POOLING_DISCLAIMER = (
    "Ringkasan ini hanya penjumlahan informasional dari kuota masing-masing "
    "akun yang diketahui. Penyimpanan setiap akun dan penyedia tetap terpisah "
    "dan tidak digabungkan menjadi satu ruang penyimpanan fisik."
)


def validate_quota_numbers(
    total: int | None,
    used: int | None,
) -> tuple[bool, int | None, float | None, str | None]:
    """Validates provider quota bytes without silently clamping inconsistent data.

    Returns `(is_valid, available_bytes, usage_percent, inconsistency_reason)`.
    """
    if total is None or used is None:
        return False, None, None, None
    if total <= 0:
        return (
            False,
            None,
            None,
            "Kapasitas total dari penyedia tidak valid atau tidak disediakan.",
        )
    if used < 0:
        return (
            False,
            None,
            None,
            "Data kapasitas terpakai dari penyedia bernilai negatif (tidak valid).",
        )
    if used > total:
        return (
            False,
            None,
            None,
            "Data kuota penyedia tidak konsisten (kapasitas terpakai melebihi total).",
        )
    available = total - used
    percent = round((used / total) * 100.0, 2)
    return True, available, percent, None


class CapacityService:
    """Manages per-drive quota inspection, freshness evaluation, and controlled refresh."""

    def __init__(
        self,
        *,
        db_pool: DatabasePool,
        file_manager_service: FileManagerService,
        adapter: CloudDriveProviderAdapter,
        stale_after_seconds: int = QUOTA_STALE_AFTER_SECONDS,
    ) -> None:
        self._db_pool = db_pool
        self._files = file_manager_service
        self._adapter = adapter
        self._stale_after_seconds = max(60, stale_after_seconds)

    def get_dashboard(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        refresh: bool = False,
    ) -> CapacityDashboardResponse:
        rows = self._fetch_user_drive_rows(conn, user_id=user_id)
        if refresh and rows:
            self._refresh_multiple_drives(conn, user_id=user_id, drive_rows=rows)
            rows = self._fetch_user_drive_rows(conn, user_id=user_id)

        now = datetime.now(timezone.utc)
        items = [self._row_to_capacity_item(row, now=now) for row in rows]
        summary = self._build_informational_summary(items)
        return CapacityDashboardResponse(
            drives=items,
            summary=summary,
            stale_after_seconds=self._stale_after_seconds,
            generated_at=now,
        )

    def get_drive_capacity(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> DriveCapacityItemResponse:
        row = self._fetch_single_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )
        return self._row_to_capacity_item(row, now=datetime.now(timezone.utc))

    def refresh_drive_capacity(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_id: UUID,
    ) -> DriveCapacityItemResponse:
        row = self._fetch_single_drive_row(conn, user_id=user_id, drive_id=drive_id)
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Akun drive tidak ditemukan.",
            )
        self._refresh_single_drive_in_conn(conn, drive_row=row)
        updated = self._fetch_single_drive_row(conn, user_id=user_id, drive_id=drive_id)
        assert updated is not None
        return self._row_to_capacity_item(updated, now=datetime.now(timezone.utc))

    # -----------------------------------------------------------------------
    # Internal Refresh & Freshness Helpers
    # -----------------------------------------------------------------------

    def _refresh_multiple_drives(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        drive_rows: list[dict],
    ) -> None:
        del user_id
        if len(drive_rows) == 1:
            self._refresh_single_drive_in_conn(conn, drive_row=drive_rows[0])
            return

        workers = min(_MAX_CONCURRENT_QUOTA_REFRESH, len(drive_rows))
        with ThreadPoolExecutor(max_workers=workers) as executor:
            futures = [
                executor.submit(self._refresh_single_drive_worker, row)
                for row in drive_rows
            ]
            for fut in as_completed(futures):
                fut.result()

    def _refresh_single_drive_worker(self, drive_row: dict) -> None:
        with self._db_pool.connection() as worker_conn:
            self._refresh_single_drive_in_conn(worker_conn, drive_row=drive_row)

    def _refresh_single_drive_in_conn(
        self,
        conn: psycopg.Connection,
        *,
        drive_row: dict,
    ) -> None:
        drive_id: UUID = drive_row["drive_id"]
        now = datetime.now(timezone.utc)
        has_previous_valid, _, _, _ = validate_quota_numbers(
            drive_row["kapasitas_total"], drive_row["kapasitas_terpakai"]
        )

        try:
            ctx = self._files._build_drive_context(conn, drive_row=drive_row)
            quota = self._adapter.get_quota(ctx)
        except HTTPException as exc:
            self._record_refresh_failure(
                conn,
                drive_id=drive_id,
                has_previous_valid=has_previous_valid,
                error_message=str(exc.detail),
                now=now,
            )
            return
        except ProviderAdapterError as exc:
            self._files._handle_provider_failure(conn, drive_row=drive_row, error=exc)
            self._record_refresh_failure(
                conn,
                drive_id=drive_id,
                has_previous_valid=has_previous_valid,
                error_message=exc.message,
                now=now,
            )
            return

        total = quota.kapasitas_total
        used = quota.kapasitas_terpakai
        is_valid, _, _, inconsistency = validate_quota_numbers(total, used)

        if is_valid:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE drive_accounts
                    SET kapasitas_total = %s,
                        kapasitas_terpakai = %s
                    WHERE drive_id = %s
                    """,
                    (total, used, drive_id),
                )
                cur.execute(
                    """
                    UPDATE drive_account_states
                    SET quota_refreshed_at = %s,
                        quota_status = 'fresh',
                        quota_error_message = NULL,
                        updated_at = %s
                    WHERE drive_id = %s
                    """,
                    (now, now, drive_id),
                )
            conn.commit()
            return

        # Provider returned missing or inconsistent quota data: preserve last known valid values!
        next_status = "stale" if has_previous_valid else (
            "error" if inconsistency else "unavailable"
        )
        reason = inconsistency or "Penyedia tidak melaporkan informasi kuota lengkap untuk akun ini."
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE drive_account_states
                SET quota_status = %s,
                    quota_error_message = %s,
                    updated_at = %s
                WHERE drive_id = %s
                """,
                (next_status, reason, now, drive_id),
            )
        conn.commit()

    def _record_refresh_failure(
        self,
        conn: psycopg.Connection,
        *,
        drive_id: UUID,
        has_previous_valid: bool,
        error_message: str,
        now: datetime,
    ) -> None:
        # Preserve existing valid kapasitas_total / kapasitas_terpakai on failure!
        next_status = "stale" if has_previous_valid else "error"
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE drive_account_states
                SET quota_status = %s,
                    quota_error_message = %s,
                    updated_at = %s
                WHERE drive_id = %s
                """,
                (next_status, error_message[:400], now, drive_id),
            )
        conn.commit()

    def _row_to_capacity_item(
        self,
        row: dict,
        *,
        now: datetime,
    ) -> DriveCapacityItemResponse:
        total: int | None = row["kapasitas_total"]
        used: int | None = row["kapasitas_terpakai"]
        refreshed_at: datetime | None = row["quota_refreshed_at"]
        stored_status: str = row["quota_status"] or "unavailable"
        error_message: str | None = row["quota_error_message"]

        is_valid, available, usage_percent, inconsistency = validate_quota_numbers(
            total, used
        )

        if not is_valid:
            # Never show invalid/missing values as 0 or clamp them.
            effective_status = (
                "error"
                if (inconsistency is not None or stored_status == "error")
                else "unavailable"
            )
            effective_error = inconsistency or error_message
            return DriveCapacityItemResponse(
                drive_id=row["drive_id"],
                provider=row["provider"],
                provider_label=_PROVIDER_LABELS.get(row["provider"], row["provider"]),
                account_email=row["account_email"],
                display_name=row["display_name"],
                connection_status=row["connection_status"] or "connected",
                quota_status=effective_status,
                is_stale=False,
                kapasitas_total=None,
                kapasitas_terpakai=None,
                kapasitas_tersedia=None,
                usage_percent=None,
                quota_refreshed_at=refreshed_at,
                quota_error_message=effective_error,
            )

        is_time_stale = (
            refreshed_at is None
            or (now - refreshed_at) > timedelta(seconds=self._stale_after_seconds)
        )
        is_stale = stored_status in ("stale", "error") or is_time_stale
        effective_status = "stale" if is_stale else "fresh"

        return DriveCapacityItemResponse(
            drive_id=row["drive_id"],
            provider=row["provider"],
            provider_label=_PROVIDER_LABELS.get(row["provider"], row["provider"]),
            account_email=row["account_email"],
            display_name=row["display_name"],
            connection_status=row["connection_status"] or "connected",
            quota_status=effective_status,
            is_stale=is_stale,
            kapasitas_total=total,
            kapasitas_terpakai=used,
            kapasitas_tersedia=available,
            usage_percent=usage_percent,
            quota_refreshed_at=refreshed_at,
            quota_error_message=error_message,
        )

    @staticmethod
    def _build_informational_summary(
        items: list[DriveCapacityItemResponse],
    ) -> CapacityInformationalSummaryResponse:
        known = [
            i
            for i in items
            if i.kapasitas_total is not None
            and i.kapasitas_terpakai is not None
            and i.kapasitas_tersedia is not None
        ]
        if not known:
            return CapacityInformationalSummaryResponse(
                total_drives=len(items),
                drives_with_known_quota=0,
                sum_known_total_bytes=None,
                sum_known_used_bytes=None,
                sum_known_available_bytes=None,
                disclaimer=_NO_POOLING_DISCLAIMER,
            )
        return CapacityInformationalSummaryResponse(
            total_drives=len(items),
            drives_with_known_quota=len(known),
            sum_known_total_bytes=sum(i.kapasitas_total or 0 for i in known),
            sum_known_used_bytes=sum(i.kapasitas_terpakai or 0 for i in known),
            sum_known_available_bytes=sum(i.kapasitas_tersedia or 0 for i in known),
            disclaimer=_NO_POOLING_DISCLAIMER,
        )

    def _fetch_user_drive_rows(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
    ) -> list[dict]:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    d.drive_id,
                    d.user_id,
                    d.provider,
                    d.account_email,
                    d.remote_account_id,
                    d.kapasitas_total,
                    d.kapasitas_terpakai,
                    s.credential_ref,
                    s.display_name,
                    COALESCE(s.connection_status, 'connected') AS connection_status,
                    s.quota_refreshed_at,
                    COALESCE(s.quota_status, 'unavailable') AS quota_status,
                    s.quota_error_message
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.user_id = %s
                ORDER BY d.connected_at ASC, d.drive_id ASC
                """,
                (user_id,),
            )
            return list(cur.fetchall())

    def _fetch_single_drive_row(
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
                    d.kapasitas_total,
                    d.kapasitas_terpakai,
                    s.credential_ref,
                    s.display_name,
                    COALESCE(s.connection_status, 'connected') AS connection_status,
                    s.quota_refreshed_at,
                    COALESCE(s.quota_status, 'unavailable') AS quota_status,
                    s.quota_error_message
                FROM drive_accounts d
                LEFT JOIN drive_account_states s ON s.drive_id = d.drive_id
                WHERE d.drive_id = %s AND d.user_id = %s
                """,
                (drive_id, user_id),
            )
            return cur.fetchone()
