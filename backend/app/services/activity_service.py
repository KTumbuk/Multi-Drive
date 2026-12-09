"""Centralized, permission-aware Activity History service (`activity_logs`).

Security & visibility invariants:
- `activity_logs.user_id` strictly identifies the actor who performed the action.
- A requesting user `U` can view an activity row if and only if:
    1) `activity.user_id == U` (actor's own activity), OR
    2) `activity.item_id IS NOT NULL` AND `drive_items(item_id) -> drive_accounts.user_id == U`
       (Owner visibility into collaborator actions on items owned by `U`).
- Collaborators NEVER see unrelated private activity from another user.
- Secrets (tokens, passwords, authorization headers, file bytes) are NEVER stored in `detail`.
- Failed operations are NEVER recorded as successful activities.
"""

from __future__ import annotations

import json
import logging
import re
from datetime import datetime, timezone
from uuid import UUID

import psycopg
from fastapi import HTTPException, status

from ..providers.oauth_base import provider_display_name
from ..schemas import ActivityListResponse, ActivityLogItemResponse
from .activity_hook import SharingEventType

logger = logging.getLogger("multidrive.activity")

_REDACT_PATTERN = re.compile(
    r"(?i)(bearer\s+\S+|access_token\S*|refresh_token\S*|password\S*|client_secret\S*)"
)

_SHARING_EVENT_MAP: dict[SharingEventType, str] = {
    SharingEventType.SHARE_CREATED: "item_shared",
    SharingEventType.COLLABORATOR_INVITED: "collaborator_invited",
    SharingEventType.INVITATION_ACCEPTED: "invitation_accepted",
    SharingEventType.INVITATION_REJECTED: "invitation_rejected",
    SharingEventType.PERMISSION_UPDATED: "permission_changed",
    SharingEventType.COLLABORATOR_REMOVED: "collaborator_removed",
    SharingEventType.SHARE_REVOKED: "share_revoked",
    SharingEventType.SHARING_STATUS_CHANGED: "sharing_status_changed",
}

_CATEGORY_MAP: dict[str, str] = {
    "drive_connected": "drive",
    "drive_disconnected": "drive",
    "drive_reauthorized": "drive",
    "file_uploaded": "file",
    "file_downloaded": "file",
    "folder_created": "file",
    "item_renamed": "file",
    "item_moved": "file",
    "item_trashed": "file",
    "item_restored": "file",
    "item_deleted_permanently": "file",
    "trash_emptied": "file",
    "item_shared": "sharing",
    "collaborator_invited": "sharing",
    "invitation_accepted": "sharing",
    "invitation_rejected": "sharing",
    "permission_changed": "sharing",
    "collaborator_removed": "sharing",
    "share_revoked": "sharing",
    "sharing_status_changed": "sharing",
    "guest_link_created": "sharing",
    "guest_link_revoked": "sharing",
}

_VALID_ACTIVITY_TYPES: frozenset[str] = frozenset(_CATEGORY_MAP.keys())
_VALID_CATEGORIES: frozenset[str] = frozenset({"drive", "file", "sharing"})


def _sanitize_text(value: str | None, *, max_len: int = 300) -> str | None:
    if value is None:
        return None
    cleaned = _REDACT_PATTERN.sub("[REDACTED]", str(value).strip())
    if not cleaned:
        return None
    return cleaned[:max_len]


def _encode_detail(payload: dict[str, object | None] | None) -> str | None:
    if not payload:
        return None
    sanitized: dict[str, object] = {}
    for k, v in payload.items():
        if v is None:
            continue
        if isinstance(v, str):
            s = _sanitize_text(v)
            if s is not None:
                sanitized[k] = s
        elif isinstance(v, (int, float, bool)):
            sanitized[k] = v
        else:
            s = _sanitize_text(str(v))
            if s is not None:
                sanitized[k] = s
    if not sanitized:
        return None
    return json.dumps(sanitized, ensure_ascii=False, separators=(",", ":"))


def _parse_detail(raw_detail: str | None) -> dict[str, object]:
    if not raw_detail:
        return {}
    raw = raw_detail.strip()
    if raw.startswith("{"):
        try:
            decoded = json.loads(raw)
            if isinstance(decoded, dict):
                return decoded
        except json.JSONDecodeError:
            pass
    # Legacy/plain key=value detail fallback from SharingService hook
    parsed: dict[str, object] = {}
    if ";" in raw or "=" in raw:
        for part in raw.split(";"):
            if "=" in part:
                k, v = part.split("=", 1)
                parsed[k.strip()] = v.strip()
        if parsed:
            return parsed
    return {"note": raw}


def _format_indonesian_description(
    *,
    aktivitas: str,
    actor_name: str,
    is_self: bool,
    item_name: str | None,
    item_type: str | None,
    account_email: str | None,
    detail_map: dict[str, object],
) -> tuple[str, str | None]:
    subject = "Anda" if is_self else actor_name
    target_name = item_name or str(detail_map.get("item_name") or "").strip() or None
    kind_label = "folder" if (item_type or detail_map.get("item_type")) == "folder" else "file"
    drive_label = account_email or str(detail_map.get("account_email") or "").strip() or None

    provider_label = provider_display_name(
        str(detail_map.get("provider") or "google_drive")
    )

    if aktivitas == "drive_connected":
        desc = f"{subject} menghubungkan akun {provider_label} {drive_label or ''}".strip()
        return desc, None
    if aktivitas == "drive_disconnected":
        desc = f"{subject} melepas akun {provider_label} {drive_label or ''}".strip()
        return desc, None
    if aktivitas == "drive_reauthorized":
        desc = f"{subject} melakukan otorisasi ulang akun {provider_label} {drive_label or ''}".strip()
        return desc, None
    if aktivitas == "file_uploaded":
        desc = f'{subject} mengunggah file "{target_name or "tanpa nama"}"'
        return desc, (f"Ke akun {drive_label}" if drive_label else None)
    if aktivitas == "file_downloaded":
        desc = f'{subject} mengunduh file "{target_name or "tanpa nama"}"'
        return desc, None
    if aktivitas == "folder_created":
        desc = f'{subject} membuat folder "{target_name or "tanpa nama"}"'
        return desc, (f"Di akun {drive_label}" if drive_label else None)
    if aktivitas == "item_renamed":
        old_name = str(detail_map.get("old_name") or "").strip()
        new_name = str(detail_map.get("new_name") or target_name or "").strip()
        if old_name and new_name:
            desc = f'{subject} mengubah nama {kind_label} "{old_name}" menjadi "{new_name}"'
        else:
            desc = f'{subject} mengubah nama {kind_label} "{target_name or "tanpa nama"}"'
        return desc, None
    if aktivitas == "item_moved":
        dest = str(detail_map.get("destination") or "").strip()
        desc = f'{subject} memindahkan {kind_label} "{target_name or "tanpa nama"}"'
        return desc, (f"Tujuan: {dest}" if dest else None)
    if aktivitas == "item_trashed":
        desc = f'{subject} memindahkan {kind_label} "{target_name or "tanpa nama"}" ke Sampah'
        return desc, None
    if aktivitas == "item_restored":
        desc = f'{subject} memulihkan {kind_label} "{target_name or "tanpa nama"}" dari Sampah'
        return desc, None
    if aktivitas == "item_deleted_permanently":
        desc = f'{subject} menghapus permanen {kind_label} "{target_name or "tanpa nama"}"'
        return desc, None
    if aktivitas == "trash_emptied":
        desc = (
            f'{subject} mengosongkan Sampah pada akun {drive_label}'
            if drive_label
            else f'{subject} mengosongkan Sampah'
        )
        return desc, None
    if aktivitas == "item_shared":
        desc = f'{subject} mulai membagikan {kind_label} "{target_name or "tanpa nama"}"'
        return desc, None
    if aktivitas == "collaborator_invited":
        recipient = str(detail_map.get("recipient") or "").strip()
        perm = str(detail_map.get("permission") or "").strip()
        desc = (
            f'{subject} mengundang {recipient} ke "{target_name or "item"}"'
            if recipient
            else f'{subject} mengundang kolaborator ke "{target_name or "item"}"'
        )
        return desc, (f"Izin: {perm}" if perm else None)
    if aktivitas == "invitation_accepted":
        desc = f'{subject} menerima undangan kolaborasi untuk "{target_name or "item"}"'
        return desc, None
    if aktivitas == "invitation_rejected":
        desc = f'{subject} menolak undangan kolaborasi untuk "{target_name or "item"}"'
        return desc, None
    if aktivitas == "permission_changed":
        perm = str(detail_map.get("permission") or "").strip()
        desc = f'{subject} mengubah izin kolaborator pada "{target_name or "item"}"'
        return desc, (f"Izin baru: {perm}" if perm else None)
    if aktivitas == "collaborator_removed":
        desc = f'{subject} menghapus akses kolaborator pada "{target_name or "item"}"'
        return desc, None
    if aktivitas == "share_revoked":
        desc = f'{subject} mencabut akses berbagi untuk "{target_name or "item"}"'
        return desc, None
    if aktivitas == "sharing_status_changed":
        is_priv = str(detail_map.get("is_private") or "").lower() == "true"
        status_text = "Privat" if is_priv else "Dibagikan"
        desc = f'{subject} mengubah status "{target_name or "item"}" menjadi {status_text}'
        return desc, None
    if aktivitas == "guest_link_created":
        max_claims = detail_map.get("batas_unduhan")
        desc = f'{subject} membuat tautan unduhan Guest untuk "{target_name or "file"}"'
        return desc, (f"Batas klaim: {max_claims}" if max_claims is not None else None)
    if aktivitas == "guest_link_revoked":
        desc = f'{subject} mencabut tautan unduhan Guest untuk "{target_name or "file"}"'
        return desc, None

    return f'{subject} melakukan aktivitas pada "{target_name or "akun"}"', None


class ActivityService:
    """Persists and queries authorization-enforced user activity logs in PostgreSQL."""

    # Conforms to `SharingActivityHook` so `SharingService` records inside its own transaction.
    def record_event(
        self,
        conn: psycopg.Connection,
        *,
        actor_user_id: UUID,
        item_id: UUID | None,
        event_type: SharingEventType,
        detail: str | None = None,
    ) -> None:
        aktivitas = _SHARING_EVENT_MAP.get(event_type, event_type.value)
        detail_map = _parse_detail(detail)
        self.record_activity(
            conn,
            user_id=actor_user_id,
            aktivitas=aktivitas,
            item_id=item_id,
            detail=detail_map or None,
            commit=False,
        )

    def record_activity(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        aktivitas: str,
        item_id: UUID | None = None,
        detail: dict[str, object | None] | None = None,
        commit: bool = False,
    ) -> UUID | None:
        """Inserts a single validated activity log entry in UTC.

        Never stores secrets; callers set `commit=False` when participating in an
        existing multi-table transaction, or `commit=True` for post-provider events.
        """
        encoded_detail = _encode_detail(detail)
        now = datetime.now(timezone.utc)
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO activity_logs (user_id, item_id, aktivitas, activity_at, detail)
                VALUES (%s, %s, %s, %s, %s)
                RETURNING activity_id
                """,
                (user_id, item_id, aktivitas, now, encoded_detail),
            )
            row = cur.fetchone()
        if commit:
            conn.commit()
        return row["activity_id"] if row else None

    def record_activity_safe(
        self,
        conn: psycopg.Connection,
        *,
        user_id: UUID,
        aktivitas: str,
        item_id: UUID | None = None,
        detail: dict[str, object | None] | None = None,
        commit: bool = True,
    ) -> UUID | None:
        """Best-effort recorder used after an external provider action has already succeeded."""
        try:
            return self.record_activity(
                conn,
                user_id=user_id,
                aktivitas=aktivitas,
                item_id=item_id,
                detail=detail,
                commit=commit,
            )
        except Exception as exc:
            try:
                conn.rollback()
            except Exception:
                pass
            logger.warning(
                "Audit warning: provider action '%s' succeeded, but activity persistence failed (%s).",
                aktivitas,
                type(exc).__name__,
            )
            return None

    def list_activities(
        self,
        conn: psycopg.Connection,
        *,
        viewer_user_id: UUID,
        limit: int = 25,
        offset: int = 0,
        activity_type: str | None = None,
        category: str | None = None,
        item_id: UUID | None = None,
        date_from: datetime | None = None,
        date_to: datetime | None = None,
    ) -> ActivityListResponse:
        # Strict backend visibility predicate: actor == viewer OR owner(item) == viewer.
        clauses = ["(a.user_id = %s OR d.user_id = %s)"]
        params: list[object] = [viewer_user_id, viewer_user_id]

        if activity_type and activity_type.strip():
            cleaned_type = activity_type.strip().lower()
            if cleaned_type not in _VALID_ACTIVITY_TYPES:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Filter jenis aktivitas tidak dikenali.",
                )
            clauses.append("a.aktivitas = %s")
            params.append(cleaned_type)

        if category and category.strip():
            cleaned_cat = category.strip().lower()
            if cleaned_cat not in _VALID_CATEGORIES:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Filter kategori aktivitas tidak valid (gunakan drive, file, atau sharing).",
                )
            matching_types = [k for k, v in _CATEGORY_MAP.items() if v == cleaned_cat]
            clauses.append("a.aktivitas = ANY(%s)")
            params.append(matching_types)

        if item_id is not None:
            clauses.append("a.item_id = %s")
            params.append(item_id)

        if date_from is not None:
            clauses.append("a.activity_at >= %s")
            params.append(date_from)

        if date_to is not None:
            clauses.append("a.activity_at <= %s")
            params.append(date_to)

        where_sql = " AND ".join(clauses)

        with conn.cursor() as cur:
            cur.execute(
                f"""
                SELECT COUNT(*) AS total
                FROM activity_logs a
                LEFT JOIN drive_items i ON i.item_id = a.item_id
                LEFT JOIN drive_accounts d ON d.drive_id = i.drive_id
                WHERE {where_sql}
                """,
                params,
            )
            total = int(cur.fetchone()["total"])

            cur.execute(
                f"""
                SELECT
                    a.activity_id,
                    a.user_id AS actor_user_id,
                    actor_u.nama AS actor_name,
                    a.item_id,
                    i.nama_item,
                    i.tipe_item,
                    d.account_email,
                    a.aktivitas,
                    a.activity_at,
                    a.detail
                FROM activity_logs a
                JOIN users actor_u ON actor_u.user_id = a.user_id
                LEFT JOIN drive_items i ON i.item_id = a.item_id
                LEFT JOIN drive_accounts d ON d.drive_id = i.drive_id
                WHERE {where_sql}
                ORDER BY a.activity_at DESC, a.activity_id DESC
                LIMIT %s OFFSET %s
                """,
                [*params, limit, offset],
            )
            rows = list(cur.fetchall())

        items = [
            self._row_to_response(row, viewer_user_id=viewer_user_id) for row in rows
        ]
        return ActivityListResponse(
            items=items,
            total=total,
            limit=limit,
            offset=offset,
            has_more=(offset + len(items)) < total,
        )

    def get_activity(
        self,
        conn: psycopg.Connection,
        *,
        viewer_user_id: UUID,
        activity_id: UUID,
    ) -> ActivityLogItemResponse:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    a.activity_id,
                    a.user_id AS actor_user_id,
                    actor_u.nama AS actor_name,
                    a.item_id,
                    i.nama_item,
                    i.tipe_item,
                    d.account_email,
                    a.aktivitas,
                    a.activity_at,
                    a.detail
                FROM activity_logs a
                JOIN users actor_u ON actor_u.user_id = a.user_id
                LEFT JOIN drive_items i ON i.item_id = a.item_id
                LEFT JOIN drive_accounts d ON d.drive_id = i.drive_id
                WHERE a.activity_id = %s
                  AND (a.user_id = %s OR d.user_id = %s)
                """,
                (activity_id, viewer_user_id, viewer_user_id),
            )
            row = cur.fetchone()
        if row is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Catatan aktivitas tidak ditemukan.",
            )
        return self._row_to_response(row, viewer_user_id=viewer_user_id)

    @staticmethod
    def _row_to_response(
        row: dict,
        *,
        viewer_user_id: UUID,
    ) -> ActivityLogItemResponse:
        aktivitas: str = row["aktivitas"]
        is_self = row["actor_user_id"] == viewer_user_id
        detail_map = _parse_detail(row.get("detail"))
        item_name = row.get("nama_item") or (
            str(detail_map.get("item_name")).strip()
            if detail_map.get("item_name")
            else None
        )
        item_type = row.get("tipe_item") or (
            str(detail_map.get("item_type")).strip()
            if detail_map.get("item_type")
            else None
        )
        account_email = row.get("account_email") or (
            str(detail_map.get("account_email")).strip()
            if detail_map.get("account_email")
            else None
        )
        description, safe_detail = _format_indonesian_description(
            aktivitas=aktivitas,
            actor_name=row["actor_name"],
            is_self=is_self,
            item_name=item_name,
            item_type=item_type,
            account_email=account_email,
            detail_map=detail_map,
        )
        return ActivityLogItemResponse(
            activity_id=row["activity_id"],
            aktivitas=aktivitas,
            category=_CATEGORY_MAP.get(aktivitas, "file"),
            description=description,
            actor_user_id=row["actor_user_id"],
            actor_name=row["actor_name"],
            is_self_actor=is_self,
            item_id=row.get("item_id"),
            item_name=item_name,
            item_type=item_type,
            account_email=account_email,
            activity_at=row["activity_at"],
            safe_detail=safe_detail,
        )
