"""Automated tests for Milestone 6: Per-Drive Capacity Dashboard & Activity History.

Verifies:
- Accurate per-drive quota calculation (`available = total - used`), no pooling.
- Unknown/missing and inconsistent (`used > total`) quotas never fabricated as 0 or clamped.
- Stale detection, manual refresh, and preserving last known valid values on refresh failure.
- Real activity recording on drive/file/sharing success, zero recording on failures.
- Newest-first ordering, pagination, filtering, and strict Owner/Collaborator/Stranger isolation.
"""

from __future__ import annotations

import os
from datetime import datetime, timedelta, timezone
from uuid import UUID

import psycopg
from fastapi.testclient import TestClient

from app.config import Settings, get_settings
from app.credentials.store import InMemoryCredentialStore, SecretBox
from app.main import create_app
from app.providers.google_drive_adapter import (
    GOOGLE_FOLDER_MIME_TYPE,
    ProviderAdapterError,
    RemoteDriveCapabilities,
    RemoteDriveItem,
)
from app.providers.rclone_runner import RcloneQuotaInfo
from tests.test_drives_api import FakeGoogleOAuthProvider
from tests.test_files_api import (
    FakeCloudDriveAdapter,
    _connect_drive,
    _register_user,
    _unique_email,
)


class _FailableQuotaAdapter(FakeCloudDriveAdapter):
    def __init__(self) -> None:
        super().__init__()
        self.fail_quota_for_drive: dict[UUID, ProviderAdapterError] = {}

    def get_quota(self, ctx):
        err = self.fail_quota_for_drive.get(ctx.drive_id)
        if err is not None:
            raise err
        return super().get_quota(ctx)


def _full_caps() -> RemoteDriveCapabilities:
    return RemoteDriveCapabilities(
        can_edit=True,
        can_rename=True,
        can_delete=True,
        can_trash=True,
        can_move_item_within_drive=True,
        can_add_children=True,
        can_download=True,
    )


def test_capacity_dashboard_validation_freshness_failure_and_isolation():
    base = get_settings()
    test_settings = Settings(
        database_url=base.database_url,
        app_host=base.app_host,
        app_port=base.app_port,
        session_ttl_hours=base.session_ttl_hours,
        login_rate_limit_per_min=100,
        register_rate_limit_per_min=100,
    )
    box = SecretBox(os.urandom(32))
    cred_store = InMemoryCredentialStore(box)
    fake_google = FakeGoogleOAuthProvider()
    adapter = _FailableQuotaAdapter()

    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=cred_store,
        google_provider=fake_google,
        drive_adapter=adapter,
    )

    email_a = _unique_email("m6_cap_a")
    email_b = _unique_email("m6_cap_b")

    with TestClient(app) as client:
        try:
            _, token_a = _register_user(client, "User Kapasitas A", email_a)
            _, token_b = _register_user(client, "User Kapasitas B", email_b)
            h_a = {"Authorization": f"Bearer {token_a}"}
            h_b = {"Authorization": f"Bearer {token_b}"}

            d1 = _connect_drive(
                client,
                fake_google,
                h_a,
                code="m6-d1",
                sub="sub-m6-d1",
                email="personal@gmail.com",
            )
            d2 = _connect_drive(
                client,
                fake_google,
                h_a,
                code="m6-d2",
                sub="sub-m6-d2",
                email="campus@univ.ac.id",
            )
            d3 = _connect_drive(
                client,
                fake_google,
                h_a,
                code="m6-d3",
                sub="sub-m6-d3",
                email="weird@gmail.com",
            )

            # d1: valid 15 GB total / 5 GB used -> 10 GB available
            adapter.quotas_by_drive[d1] = RcloneQuotaInfo(
                kapasitas_total=15_000_000_000,
                kapasitas_terpakai=5_000_000_000,
            )
            # d2: provider returns unknown/unavailable quota (None) -> must NOT become 0!
            adapter.quotas_by_drive[d2] = RcloneQuotaInfo(
                kapasitas_total=None,
                kapasitas_terpakai=None,
            )
            # d3: provider returns inconsistent quota (used > total) -> must NOT silently clamp!
            adapter.quotas_by_drive[d3] = RcloneQuotaInfo(
                kapasitas_total=10_000_000,
                kapasitas_terpakai=25_000_000,
            )

            # Clear initial connect quota on d2/d3 so refresh tests clean unavailable/inconsistent states
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "UPDATE drive_accounts SET kapasitas_total = NULL, kapasitas_terpakai = NULL WHERE drive_id = ANY(%s)",
                        ([d2, d3],),
                    )
                    cur.execute(
                        "UPDATE drive_account_states SET quota_status = 'unavailable', quota_refreshed_at = NULL WHERE drive_id = ANY(%s)",
                        ([d2, d3],),
                    )
                conn.commit()

            # Explicit refresh across all drives
            dash = client.get("/api/v1/drives/capacity?refresh=true", headers=h_a)
            assert dash.status_code == 200, dash.text
            body = dash.json()
            assert body["summary"]["total_drives"] == 3
            assert body["summary"]["drives_with_known_quota"] == 1
            assert "terpisah" in body["summary"]["disclaimer"].lower()

            by_id = {d["drive_id"]: d for d in body["drives"]}
            assert by_id[str(d1)]["quota_status"] == "fresh"
            assert by_id[str(d1)]["is_stale"] is False
            assert by_id[str(d1)]["kapasitas_total"] == 15_000_000_000
            assert by_id[str(d1)]["kapasitas_terpakai"] == 5_000_000_000
            assert by_id[str(d1)]["kapasitas_tersedia"] == 10_000_000_000
            assert by_id[str(d1)]["usage_percent"] == 33.33

            assert by_id[str(d2)]["quota_status"] == "unavailable"
            assert by_id[str(d2)]["kapasitas_total"] is None
            assert by_id[str(d2)]["kapasitas_tersedia"] is None

            assert by_id[str(d3)]["quota_status"] == "error"
            assert by_id[str(d3)]["kapasitas_tersedia"] is None
            assert "tidak konsisten" in (by_id[str(d3)]["quota_error_message"] or "").lower()

            # Backdate d1 quota_refreshed_at to 1 hour ago -> detected as stale without provider call
            old_ts = datetime.now(timezone.utc) - timedelta(hours=1)
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "UPDATE drive_account_states SET quota_refreshed_at = %s WHERE drive_id = %s",
                        (old_ts, d1),
                    )
                conn.commit()

            stale_check = client.get(f"/api/v1/drives/{d1}/capacity", headers=h_a)
            assert stale_check.status_code == 200
            assert stale_check.json()["quota_status"] == "stale"
            assert stale_check.json()["is_stale"] is True

            # Refresh failure on d1 MUST preserve last known valid 15 GB / 5 GB values!
            adapter.fail_quota_for_drive[d1] = ProviderAdapterError(
                "Batas permintaan Google Drive tercapai.", status_code=429
            )
            failed_ref = client.post(
                f"/api/v1/drives/{d1}/capacity/refresh", headers=h_a
            )
            assert failed_ref.status_code == 200
            fj = failed_ref.json()
            assert fj["quota_status"] == "stale"
            assert fj["kapasitas_total"] == 15_000_000_000
            assert fj["kapasitas_terpakai"] == 5_000_000_000
            assert fj["kapasitas_tersedia"] == 10_000_000_000
            assert "Batas permintaan" in (fj["quota_error_message"] or "")

            # Cross-user isolation: User B cannot view or refresh User A's drive quota
            assert (
                client.get(f"/api/v1/drives/{d1}/capacity", headers=h_b).status_code
                == 404
            )
            assert (
                client.post(
                    f"/api/v1/drives/{d1}/capacity/refresh", headers=h_b
                ).status_code
                == 404
            )
            b_dash = client.get("/api/v1/drives/capacity", headers=h_b)
            assert b_dash.status_code == 200
            assert b_dash.json()["drives"] == []
        finally:
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "DELETE FROM users WHERE email = ANY(%s)",
                        ([email_a, email_b],),
                    )
                conn.commit()


def test_activity_history_recording_pagination_and_strict_visibility():
    base = get_settings()
    test_settings = Settings(
        database_url=base.database_url,
        app_host=base.app_host,
        app_port=base.app_port,
        session_ttl_hours=base.session_ttl_hours,
        login_rate_limit_per_min=100,
        register_rate_limit_per_min=100,
    )
    box = SecretBox(os.urandom(32))
    cred_store = InMemoryCredentialStore(box)
    fake_google = FakeGoogleOAuthProvider()
    adapter = FakeCloudDriveAdapter()

    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=cred_store,
        google_provider=fake_google,
        drive_adapter=adapter,
    )

    email_owner = _unique_email("m6_act_owner")
    email_collab = _unique_email("m6_act_collab")
    email_stranger = _unique_email("m6_act_stranger")

    with TestClient(app) as client:
        try:
            _, t_owner = _register_user(client, "Owner Aktivitas", email_owner)
            _, t_collab = _register_user(client, "Kolaborator Aktivitas", email_collab)
            _, t_stranger = _register_user(client, "Stranger Aktivitas", email_stranger)
            h_owner = {"Authorization": f"Bearer {t_owner}"}
            h_collab = {"Authorization": f"Bearer {t_collab}"}
            h_stranger = {"Authorization": f"Bearer {t_stranger}"}

            # 1. Drive connect -> logs drive_connected
            drive_id = _connect_drive(
                client,
                fake_google,
                h_owner,
                code="m6-act-d1",
                sub="sub-m6-act-d1",
                email="owner.act@gmail.com",
            )

            # 2. Owner creates private file & shared folder
            f_folder = client.post(
                "/api/v1/items/folders",
                headers=h_owner,
                json={"drive_id": str(drive_id), "name": "Folder Kolaborasi"},
            )
            assert f_folder.status_code == 201
            folder_id = f_folder.json()["item_id"]

            f_priv = client.post(
                "/api/v1/items/upload",
                headers=h_owner,
                data={"drive_id": str(drive_id)},
                files={"file": ("Rahasia.pdf", b"top secret", "application/pdf")},
            )
            assert f_priv.status_code == 201
            priv_item_id = f_priv.json()["item_id"]

            # Rename private file -> Owner activity only
            assert (
                client.patch(
                    f"/api/v1/items/{priv_item_id}",
                    headers=h_owner,
                    json={"name": "Rahasia-v2.pdf"},
                ).status_code
                == 200
            )

            # 3. Owner shares folder with Collab (view + upload) & Collab accepts
            sh = client.post(
                "/api/v1/shares",
                headers=h_owner,
                json={
                    "item_id": folder_id,
                    "recipient_email": email_collab,
                    "permissions": ["view", "upload"],
                },
            )
            assert sh.status_code == 201
            member_id = sh.json()["members"][0]["member_id"]
            assert (
                client.post(
                    f"/api/v1/invitations/{member_id}/accept", headers=h_collab
                ).status_code
                == 200
            )

            # 4. Collaborator uploads file into shared folder & downloads it
            col_up = client.post(
                "/api/v1/items/upload",
                headers=h_collab,
                data={"parent_item_id": folder_id},
                files={"file": ("TugasCollab.txt", b"isi tugas", "text/plain")},
            )
            assert col_up.status_code == 201
            col_item_id = col_up.json()["item_id"]

            assert (
                client.get(
                    f"/api/v1/items/{col_item_id}/download", headers=h_collab
                ).status_code
                == 200
            )

            # 5. Failed operation (Collab tries to delete without delete permission -> 403) must NOT be logged!
            assert (
                client.delete(
                    f"/api/v1/items/{col_item_id}", headers=h_collab
                ).status_code
                == 403
            )

            # Verify Owner's activity history: newest first, includes own actions + Collab's actions on Owner's items!
            owner_acts = client.get("/api/v1/activities?limit=50", headers=h_owner)
            assert owner_acts.status_code == 200
            owner_items = owner_acts.json()["items"]
            owner_types = [a["aktivitas"] for a in owner_items]
            assert "drive_connected" in owner_types
            assert "folder_created" in owner_types
            assert "file_uploaded" in owner_types
            assert "item_renamed" in owner_types
            assert "item_shared" in owner_types
            assert "collaborator_invited" in owner_types
            assert "invitation_accepted" in owner_types
            assert "file_downloaded" in owner_types
            assert "item_trashed" not in owner_types  # failed 403 delete was NOT logged!

            # Verify newest-first ordering
            timestamps = [a["activity_at"] for a in owner_items]
            assert timestamps == sorted(timestamps, reverse=True)

            # Verify pagination works
            p1 = client.get("/api/v1/activities?limit=2&offset=0", headers=h_owner).json()
            p2 = client.get("/api/v1/activities?limit=2&offset=2", headers=h_owner).json()
            assert len(p1["items"]) == 2
            assert p1["has_more"] is True
            assert p1["items"][0]["activity_id"] != p2["items"][0]["activity_id"]

            # Verify category filtering works
            sh_only = client.get(
                "/api/v1/activities?category=sharing", headers=h_owner
            ).json()["items"]
            assert len(sh_only) >= 3
            assert all(a["category"] == "sharing" for a in sh_only)

            # Verify Collaborator visibility: sees own actions, NEVER sees Owner's private file or drive_connected!
            collab_acts = client.get("/api/v1/activities?limit=50", headers=h_collab).json()[
                "items"
            ]
            collab_types = [a["aktivitas"] for a in collab_acts]
            assert "invitation_accepted" in collab_types
            assert "file_uploaded" in collab_types
            assert "file_downloaded" in collab_types
            assert "drive_connected" not in collab_types
            assert "item_renamed" not in collab_types
            assert all(a["item_id"] != priv_item_id for a in collab_acts)

            # Verify Stranger sees ZERO activities and gets 404 on Owner's activity_id
            stranger_acts = client.get(
                "/api/v1/activities", headers=h_stranger
            ).json()
            assert stranger_acts["items"] == []
            assert stranger_acts["total"] == 0
            any_owner_act_id = owner_items[0]["activity_id"]
            assert (
                client.get(
                    f"/api/v1/activities/{any_owner_act_id}", headers=h_stranger
                ).status_code
                == 404
            )

            # Verify no secrets appear in raw activity_logs.detail
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "SELECT detail FROM activity_logs WHERE user_id = ANY(%s) AND detail IS NOT NULL",
                        ([UUID(owner_items[0]["actor_user_id"])],),
                    )
                    for (detail_val,) in cur.fetchall():
                        assert "Bearer " not in detail_val
                        assert "at-m6" not in detail_val
                        assert "rt-m6" not in detail_val
        finally:
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "DELETE FROM users WHERE email = ANY(%s)",
                        ([email_owner, email_collab, email_stranger],),
                    )
                conn.commit()
