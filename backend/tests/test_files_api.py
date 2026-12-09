"""Automated tests for Milestone 4: unified file management, DRIVE_ITEMS sync,
rclone security/isolation, quota, cross-drive search, and strict cross-user isolation.
"""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import UUID

import psycopg
import pytest
from fastapi.testclient import TestClient

from app.config import GoogleOAuthSettings, Settings, get_settings
from app.credentials.store import (
    InMemoryCredentialStore,
    ProviderOAuthCredentials,
    SecretBox,
    build_credential_ref,
)
from app.main import create_app
from app.providers.google_drive_adapter import (
    GOOGLE_FOLDER_MIME_TYPE,
    CloudDriveProviderAdapter,
    ProviderAdapterError,
    RemoteDownloadStream,
    RemoteDriveCapabilities,
    RemoteDriveItem,
    RemoteFileListPage,
)
from app.providers.rclone_runner import (
    IsolatedDriveContext,
    RcloneError,
    RcloneQuotaInfo,
    RcloneRunner,
    sanitize_rclone_stderr,
    validate_single_segment_name,
)
from tests.test_drives_api import FakeGoogleOAuthProvider


class FakeCloudDriveAdapter(CloudDriveProviderAdapter):
    """In-memory multi-drive adapter tracking per-drive isolation strictly."""

    def __init__(self) -> None:
        self.items_by_drive: dict[UUID, dict[str, RemoteDriveItem]] = {}
        self.bytes_by_drive_item: dict[tuple[UUID, str], bytes] = {}
        self.quotas_by_drive: dict[UUID, RcloneQuotaInfo] = {}
        self.fail_list_for_drive: dict[UUID, ProviderAdapterError] = {}
        self.trashed_ids: list[tuple[UUID, str]] = []
        self._seq = 0

    def seed_item(
        self,
        drive_id: UUID,
        item: RemoteDriveItem,
        *,
        content: bytes | None = None,
    ) -> None:
        self.items_by_drive.setdefault(drive_id, {})[item.provider_item_id] = item
        if content is not None:
            self.bytes_by_drive_item[(drive_id, item.provider_item_id)] = content

    def get_quota(self, ctx: IsolatedDriveContext) -> RcloneQuotaInfo:
        return self.quotas_by_drive.get(
            ctx.drive_id,
            RcloneQuotaInfo(
                kapasitas_total=16106127360,
                kapasitas_terpakai=4294967296,
                free=11811160064,
            ),
        )

    def list_folder_via_rclone(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
    ) -> tuple[RemoteDriveItem, ...]:
        return self.list_items(ctx, folder_provider_id=folder_provider_id).items

    def list_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        folder_provider_id: str | None = None,
        shared_with_me: bool = False,
        search_query: str | None = None,
        folders_only: bool = False,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        err = self.fail_list_for_drive.get(ctx.drive_id)
        if err is not None:
            raise err

        drive_items = list(self.items_by_drive.get(ctx.drive_id, {}).values())
        result: list[RemoteDriveItem] = []
        for item in drive_items:
            if item.trashed:
                continue
            if folders_only and not item.is_folder:
                continue
            if search_query:
                if search_query.lower() in item.name.lower():
                    result.append(item)
                continue
            if shared_with_me and not folder_provider_id:
                if item.shared and not item.owned_by_me:
                    result.append(item)
                continue
            target_parent = folder_provider_id or "root"
            if target_parent in item.parents:
                result.append(item)

        return RemoteFileListPage(items=tuple(result), next_page_token=None)

    def get_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        item = self.items_by_drive.get(ctx.drive_id, {}).get(provider_item_id)
        if item is None:
            raise ProviderAdapterError("Item tidak ditemukan.", status_code=404)
        return item

    def create_folder(
        self,
        ctx: IsolatedDriveContext,
        *,
        name: str,
        parent_provider_id: str | None = None,
    ) -> RemoteDriveItem:
        self._seq += 1
        pid = f"prov-folder-{self._seq}"
        now = datetime.now(timezone.utc)
        item = RemoteDriveItem(
            provider_item_id=pid,
            name=name,
            mime_type=GOOGLE_FOLDER_MIME_TYPE,
            created_at=now,
            updated_at=now,
            parents=(parent_provider_id or "root",),
            capabilities=RemoteDriveCapabilities(
                can_edit=True,
                can_rename=True,
                can_trash=True,
                can_move_item_within_drive=True,
                can_add_children=True,
                can_download=False,
            ),
        )
        self.seed_item(ctx.drive_id, item)
        return item

    def upload_file(
        self,
        ctx: IsolatedDriveContext,
        *,
        local_path: Path,
        filename: str,
        mime_type: str,
        parent_provider_id: str | None = None,
    ) -> RemoteDriveItem:
        self._seq += 1
        pid = f"prov-file-{self._seq}"
        data = local_path.read_bytes()
        now = datetime.now(timezone.utc)
        item = RemoteDriveItem(
            provider_item_id=pid,
            name=filename,
            mime_type=mime_type,
            size_bytes=len(data),
            created_at=now,
            updated_at=now,
            parents=(parent_provider_id or "root",),
            capabilities=RemoteDriveCapabilities(
                can_edit=True,
                can_rename=True,
                can_trash=True,
                can_move_item_within_drive=True,
                can_download=True,
            ),
        )
        self.seed_item(ctx.drive_id, item, content=data)
        return item

    def open_download_stream(
        self,
        ctx: IsolatedDriveContext,
        *,
        item: RemoteDriveItem,
        export_mime_type: str | None = None,
    ) -> RemoteDownloadStream:
        data = self.bytes_by_drive_item.get((ctx.drive_id, item.provider_item_id), b"")
        return RemoteDownloadStream(
            filename=item.name,
            content_type=export_mime_type or item.mime_type,
            content_length=len(data),
            chunks=iter([data]),
        )

    def rename_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_name: str,
    ) -> RemoteDriveItem:
        old = self.get_item(ctx, provider_item_id=provider_item_id)
        updated = RemoteDriveItem(
            provider_item_id=old.provider_item_id,
            name=new_name,
            mime_type=old.mime_type,
            size_bytes=old.size_bytes,
            created_at=old.created_at,
            updated_at=datetime.now(timezone.utc),
            parents=old.parents,
            shared=old.shared,
            owned_by_me=old.owned_by_me,
            trashed=old.trashed,
            capabilities=old.capabilities,
        )
        self.items_by_drive[ctx.drive_id][provider_item_id] = updated
        return updated

    def move_item(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
        new_parent_provider_id: str,
        previous_parent_ids: tuple[str, ...],
    ) -> RemoteDriveItem:
        del previous_parent_ids
        old = self.get_item(ctx, provider_item_id=provider_item_id)
        updated = RemoteDriveItem(
            provider_item_id=old.provider_item_id,
            name=old.name,
            mime_type=old.mime_type,
            size_bytes=old.size_bytes,
            created_at=old.created_at,
            updated_at=datetime.now(timezone.utc),
            parents=(new_parent_provider_id,),
            shared=old.shared,
            owned_by_me=old.owned_by_me,
            trashed=old.trashed,
            capabilities=old.capabilities,
        )
        self.items_by_drive[ctx.drive_id][provider_item_id] = updated
        return updated

    def move_to_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        old = self.get_item(ctx, provider_item_id=provider_item_id)
        self.trashed_ids.append((ctx.drive_id, provider_item_id))
        self.items_by_drive[ctx.drive_id][provider_item_id] = RemoteDriveItem(
            provider_item_id=old.provider_item_id,
            name=old.name,
            mime_type=old.mime_type,
            size_bytes=old.size_bytes,
            created_at=old.created_at,
            updated_at=datetime.now(timezone.utc),
            parents=old.parents,
            trashed=True,
            trashed_at=datetime.now(timezone.utc),
            explicitly_trashed=True,
            capabilities=old.capabilities,
        )

    def list_trashed_items(
        self,
        ctx: IsolatedDriveContext,
        *,
        search_query: str | None = None,
        page_token: str | None = None,
        page_size: int = 50,
    ) -> RemoteFileListPage:
        del page_token, page_size
        err = self.fail_list_for_drive.get(ctx.drive_id)
        if err is not None:
            raise err
        drive_items = list(self.items_by_drive.get(ctx.drive_id, {}).values())
        result: list[RemoteDriveItem] = []
        for item in drive_items:
            if not item.trashed:
                continue
            if item.explicitly_trashed is False:
                continue
            if search_query and search_query.lower() not in item.name.lower():
                continue
            result.append(item)
        return RemoteFileListPage(items=tuple(result), next_page_token=None)

    def restore_from_trash(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> RemoteDriveItem:
        old = self.get_item(ctx, provider_item_id=provider_item_id)
        updated = RemoteDriveItem(
            provider_item_id=old.provider_item_id,
            name=old.name,
            mime_type=old.mime_type,
            size_bytes=old.size_bytes,
            created_at=old.created_at,
            updated_at=datetime.now(timezone.utc),
            parents=old.parents,
            shared=old.shared,
            owned_by_me=old.owned_by_me,
            trashed=False,
            trashed_at=None,
            explicitly_trashed=False,
            capabilities=old.capabilities,
        )
        self.items_by_drive[ctx.drive_id][provider_item_id] = updated
        return updated

    def delete_permanently(
        self,
        ctx: IsolatedDriveContext,
        *,
        provider_item_id: str,
    ) -> None:
        self.get_item(ctx, provider_item_id=provider_item_id)
        self.items_by_drive[ctx.drive_id].pop(provider_item_id, None)
        self.bytes_by_drive_item.pop((ctx.drive_id, provider_item_id), None)

    def empty_trash(
        self,
        ctx: IsolatedDriveContext,
    ) -> None:
        drive_map = self.items_by_drive.get(ctx.drive_id, {})
        to_remove = [pid for pid, item in drive_map.items() if item.trashed]
        for pid in to_remove:
            drive_map.pop(pid, None)
            self.bytes_by_drive_item.pop((ctx.drive_id, pid), None)


def test_rclone_runner_validation_sanitization_and_isolated_env():
    # Name validation rejects traversal and path separators.
    for bad in ("", "   ", "../etc", "a/b", "a\\b", "..", ".", "bad\x00name"):
        with pytest.raises(RcloneError):
            validate_single_segment_name(bad)
    assert validate_single_segment_name("  Laporan Akhir 2026.pdf  ") == "Laporan Akhir 2026.pdf"

    # Stderr sanitization strips tokens & secrets.
    dirty = (
        'Error: Authorization: Bearer ya29.secret_abc123 '
        '{"access_token":"tok1","refresh_token":"1//ref_xyz","client_secret":"cs_999"}'
    )
    sanitized = sanitize_rclone_stderr(dirty)
    assert "ya29.secret_abc123" not in sanitized
    assert "1//ref_xyz" not in sanitized
    assert "cs_999" not in sanitized
    assert "[REDACTED]" in sanitized

    # Per-drive isolated env generates distinct remote names and strips stray RCLONE_* vars.
    drive_1 = uuid.uuid4()
    drive_2 = uuid.uuid4()
    oauth = GoogleOAuthSettings(client_id="cid", client_secret="csec")
    ctx1 = IsolatedDriveContext(
        drive_id=drive_1,
        account_email="a@gmail.com",
        credentials=ProviderOAuthCredentials(
            provider="google_drive",
            remote_account_id="sub-1",
            access_token="at-1",
            refresh_token="rt-1",
            expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
        ),
        google_oauth=oauth,
    )
    ctx2 = IsolatedDriveContext(
        drive_id=drive_2,
        account_email="b@gmail.com",
        credentials=ProviderOAuthCredentials(
            provider="google_drive",
            remote_account_id="sub-2",
            access_token="at-2",
            refresh_token="rt-2",
            expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
        ),
        google_oauth=oauth,
    )
    assert ctx1.remote_name != ctx2.remote_name
    env1 = RcloneRunner._build_isolated_env(ctx1)
    env2 = RcloneRunner._build_isolated_env(ctx2)
    assert f"RCLONE_CONFIG_{ctx1.remote_name.upper()}_TOKEN" in env1
    assert f"RCLONE_CONFIG_{ctx2.remote_name.upper()}_TOKEN" not in env1
    assert f"RCLONE_CONFIG_{ctx2.remote_name.upper()}_TOKEN" in env2


def _unique_email(prefix: str) -> str:
    return f"{prefix}.{uuid.uuid4().hex[:10]}@example.com"


def _register_user(client: TestClient, nama: str, email: str) -> tuple[str, str]:
    res = client.post(
        "/api/v1/auth/register",
        json={
            "nama": nama,
            "email": email,
            "password": "Password123",
            "konfirmasi_password": "Password123",
        },
    )
    assert res.status_code == 201, res.text
    body = res.json()
    return body["user"]["user_id"], body["access_token"]


def _connect_drive(
    client: TestClient,
    fake_google: FakeGoogleOAuthProvider,
    headers: dict[str, str],
    *,
    code: str,
    sub: str,
    email: str,
) -> UUID:
    fake_google.register_code(
        code,
        access_token=f"at-{code}",
        refresh_token=f"rt-{code}",
        sub=sub,
        email=email,
    )
    start = client.post(
        "/api/v1/drives/google/connect",
        headers=headers,
        json={"redirect_uri": "http://127.0.0.1:46001/oauth2callback"},
    )
    assert start.status_code == 200
    done = client.post(
        "/api/v1/drives/google/callback",
        headers=headers,
        json={"state": start.json()["state"], "code": code},
    )
    assert done.status_code == 200
    return UUID(done.json()["account"]["drive_id"])


def test_centralized_file_operations_search_quota_and_strict_isolation():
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
    fake_adapter = FakeCloudDriveAdapter()

    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=cred_store,
        google_provider=fake_google,
        drive_adapter=fake_adapter,
    )

    email_a = _unique_email("m4_usera")
    email_b = _unique_email("m4_userb")

    with TestClient(app) as client:
        try:
            _, token_a = _register_user(client, "User A", email_a)
            _, token_b = _register_user(client, "User B", email_b)
            headers_a = {"Authorization": f"Bearer {token_a}"}
            headers_b = {"Authorization": f"Bearer {token_b}"}

            drive_a1 = _connect_drive(
                client, fake_google, headers_a,
                code="m4-a1", sub="sub-m4-a1", email="personal.a@gmail.com",
            )
            drive_a2 = _connect_drive(
                client, fake_google, headers_a,
                code="m4-a2", sub="sub-m4-a2", email="campus.a@univ.ac.id",
            )
            drive_b1 = _connect_drive(
                client, fake_google, headers_b,
                code="m4-b1", sub="sub-m4-b1", email="work.b@company.com",
            )

            # Seed identical provider_item_id "shared-id-1" on TWO different drives to prove zero collision!
            caps_rw = RemoteDriveCapabilities(
                can_edit=True,
                can_rename=True,
                can_trash=True,
                can_move_item_within_drive=True,
                can_download=True,
            )
            fake_adapter.seed_item(
                drive_a1,
                RemoteDriveItem(
                    provider_item_id="shared-id-1",
                    name="Laporan Pribadi.pdf",
                    mime_type="application/pdf",
                    size_bytes=1234,
                    parents=("root",),
                    capabilities=caps_rw,
                ),
                content=b"%PDF-personal-a1",
            )
            fake_adapter.seed_item(
                drive_a2,
                RemoteDriveItem(
                    provider_item_id="shared-id-1",
                    name="Laporan Kuliah.pdf",
                    mime_type="application/pdf",
                    size_bytes=5678,
                    parents=("root",),
                    capabilities=caps_rw,
                ),
                content=b"%PDF-campus-a2",
            )
            fake_adapter.seed_item(
                drive_b1,
                RemoteDriveItem(
                    provider_item_id="shared-id-1",
                    name="Laporan Rahasia B.pdf",
                    mime_type="application/pdf",
                    size_bytes=9999,
                    parents=("root",),
                    capabilities=caps_rw,
                ),
                content=b"%PDF-secret-user-b",
            )

            # 1. Unified listing for User A shows BOTH drives with distinct item_ids and source emails.
            list_a = client.get("/api/v1/items", headers=headers_a)
            assert list_a.status_code == 200, list_a.text
            items_a = list_a.json()["items"]
            assert len(items_a) == 2
            names_a = {i["nama_item"] for i in items_a}
            assert names_a == {"Laporan Pribadi.pdf", "Laporan Kuliah.pdf"}
            assert "Laporan Rahasia B.pdf" not in names_a
            assert items_a[0]["item_id"] != items_a[1]["item_id"]
            # Never expose rclone remote names or tokens!
            assert "md_" not in list_a.text
            assert "at-m4-" not in list_a.text

            # 2. User B listing sees ONLY User B's item.
            list_b = client.get("/api/v1/items", headers=headers_b)
            assert list_b.status_code == 200
            items_b = list_b.json()["items"]
            assert len(items_b) == 1
            item_b_id = items_b[0]["item_id"]
            assert items_b[0]["nama_item"] == "Laporan Rahasia B.pdf"

            # 3. Verify PostgreSQL trigger rejects cross-drive parent_item_id!
            item_a1 = next(i for i in items_a if i["drive_id"] == str(drive_a1))
            item_a2 = next(i for i in items_a if i["drive_id"] == str(drive_a2))
            with client.app.state.db_pool.connection() as conn:
                with pytest.raises(psycopg.errors.RaiseException):
                    with conn.cursor() as cur:
                        cur.execute(
                            "UPDATE drive_items SET parent_item_id = %s WHERE item_id = %s",
                            (item_a2["item_id"], item_a1["item_id"]),
                        )
                conn.rollback()

            # 4. Create folder, upload file, download file, rename, move, trash on User A's drive_a1!
            folder_res = client.post(
                "/api/v1/items/folders",
                headers=headers_a,
                json={"drive_id": str(drive_a1), "name": "Proyek UAS"},
            )
            assert folder_res.status_code == 201, folder_res.text
            folder_a1 = folder_res.json()
            assert folder_a1["tipe_item"] == "folder"
            assert folder_a1["parent_item_id"] is None

            sub_folder_res = client.post(
                "/api/v1/items/folders",
                headers=headers_a,
                json={
                    "drive_id": str(drive_a1),
                    "name": "Lampiran",
                    "parent_item_id": folder_a1["item_id"],
                },
            )
            assert sub_folder_res.status_code == 201
            sub_folder_a1 = sub_folder_res.json()
            assert sub_folder_a1["parent_item_id"] == folder_a1["item_id"]

            upload_res = client.post(
                "/api/v1/items/upload",
                headers=headers_a,
                data={
                    "drive_id": str(drive_a1),
                    "parent_item_id": folder_a1["item_id"],
                },
                files={"file": ("catatan.txt", b"Halo Multi Drive M4!", "text/plain")},
            )
            assert upload_res.status_code == 201, upload_res.text
            uploaded = upload_res.json()
            assert uploaded["nama_item"] == "catatan.txt"
            assert uploaded["ukuran_file"] == len(b"Halo Multi Drive M4!")
            assert uploaded["parent_item_id"] == folder_a1["item_id"]

            dl_res = client.get(
                f"/api/v1/items/{uploaded['item_id']}/download",
                headers=headers_a,
            )
            assert dl_res.status_code == 200
            assert dl_res.content == b"Halo Multi Drive M4!"

            rename_res = client.patch(
                f"/api/v1/items/{uploaded['item_id']}",
                headers=headers_a,
                json={"name": "catatan-revisi.txt"},
            )
            assert rename_res.status_code == 200
            assert rename_res.json()["nama_item"] == "catatan-revisi.txt"

            # Move file into subfolder (same drive -> OK).
            move_ok = client.post(
                f"/api/v1/items/{uploaded['item_id']}/move",
                headers=headers_a,
                json={"destination_parent_item_id": sub_folder_a1["item_id"]},
            )
            assert move_ok.status_code == 200
            assert move_ok.json()["parent_item_id"] == sub_folder_a1["item_id"]

            # Prevent moving folder into itself or its descendant!
            self_move = client.post(
                f"/api/v1/items/{folder_a1['item_id']}/move",
                headers=headers_a,
                json={"destination_parent_item_id": folder_a1["item_id"]},
            )
            assert self_move.status_code == 400

            desc_move = client.post(
                f"/api/v1/items/{folder_a1['item_id']}/move",
                headers=headers_a,
                json={"destination_parent_item_id": sub_folder_a1["item_id"]},
            )
            assert desc_move.status_code == 400

            # Prevent cross-drive move (even between two drives of User A)!
            folder_a2 = client.post(
                "/api/v1/items/folders",
                headers=headers_a,
                json={"drive_id": str(drive_a2), "name": "Folder Kampus"},
            ).json()
            cross_drive_move = client.post(
                f"/api/v1/items/{uploaded['item_id']}/move",
                headers=headers_a,
                json={"destination_parent_item_id": folder_a2["item_id"]},
            )
            assert cross_drive_move.status_code == 400

            # 5. Cross-drive search returns ONLY User A's matches (never User B's).
            search_a = client.get("/api/v1/search", params={"q": "Laporan"}, headers=headers_a)
            assert search_a.status_code == 200
            found_names = {i["nama_item"] for i in search_a.json()["items"]}
            assert found_names == {"Laporan Pribadi.pdf", "Laporan Kuliah.pdf"}
            assert "Laporan Rahasia B.pdf" not in found_names

            # 6. Quota endpoint retrieves real capacity and updates PostgreSQL drive_accounts.
            quota_res = client.get(f"/api/v1/drives/{drive_a1}/quota", headers=headers_a)
            assert quota_res.status_code == 200
            assert quota_res.json()["available"] is True
            assert quota_res.json()["kapasitas_total"] == 16106127360
            assert quota_res.json()["kapasitas_terpakai"] == 4294967296

            # 7. Partial failure isolation: revoke drive_a2 -> drive_a1 files STILL returned!
            fake_adapter.fail_list_for_drive[drive_a2] = ProviderAdapterError(
                "Token dicabut.", status_code=401, requires_reauth=True
            )
            partial_res = client.get("/api/v1/items", headers=headers_a)
            assert partial_res.status_code == 200
            assert len(partial_res.json()["items"]) >= 1
            assert len(partial_res.json()["account_failures"]) == 1
            assert partial_res.json()["account_failures"][0]["drive_id"] == str(drive_a2)
            assert partial_res.json()["account_failures"][0]["requires_reauth"] is True
            fake_adapter.fail_list_for_drive.pop(drive_a2)

            # 8. Trash uses Google Drive Trash (never permanent delete) and hides from listing.
            trash_res = client.delete(f"/api/v1/items/{uploaded['item_id']}", headers=headers_a)
            assert trash_res.status_code == 200
            assert (drive_a1, uploaded["provider_item_id"]) in fake_adapter.trashed_ids
            assert (
                client.get(f"/api/v1/items/{uploaded['item_id']}", headers=headers_a).status_code
                == 404
            )

            # 9. STRICT CROSS-USER ISOLATION: User A cannot touch User B's drives or items!
            assert client.get(f"/api/v1/drives/{drive_b1}/items", headers=headers_a).status_code == 404
            assert client.get(f"/api/v1/drives/{drive_b1}/quota", headers=headers_a).status_code == 404
            assert (
                client.post(
                    "/api/v1/items/folders",
                    headers=headers_a,
                    json={"drive_id": str(drive_b1), "name": "Intruder"},
                ).status_code
                == 404
            )
            assert (
                client.post(
                    "/api/v1/items/upload",
                    headers=headers_a,
                    data={"drive_id": str(drive_b1)},
                    files={"file": ("hack.txt", b"nope", "text/plain")},
                ).status_code
                == 404
            )
            assert client.get(f"/api/v1/items/{item_b_id}", headers=headers_a).status_code == 404
            assert client.get(f"/api/v1/items/{item_b_id}/download", headers=headers_a).status_code == 404
            assert (
                client.patch(
                    f"/api/v1/items/{item_b_id}",
                    headers=headers_a,
                    json={"name": "Hijacked.pdf"},
                ).status_code
                == 404
            )
            assert (
                client.post(
                    f"/api/v1/items/{item_b_id}/move",
                    headers=headers_a,
                    json={"destination_parent_item_id": None},
                ).status_code
                == 404
            )
            assert client.delete(f"/api/v1/items/{item_b_id}", headers=headers_a).status_code == 404

            # User B's file is completely untouched!
            b_check = client.get(f"/api/v1/items/{item_b_id}/download", headers=headers_b)
            assert b_check.status_code == 200
            assert b_check.content == b"%PDF-secret-user-b"
        finally:
            with client.app.state.db_pool.connection() as conn:
                with conn.cursor() as cur:
                    cur.execute("DELETE FROM users WHERE email IN (%s, %s)", (email_a, email_b))
                conn.commit()


def test_trash_list_restore_permanent_delete_empty_and_isolation():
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
    fake_adapter = FakeCloudDriveAdapter()

    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=cred_store,
        google_provider=fake_google,
        drive_adapter=fake_adapter,
    )

    email_a = _unique_email("trash_a")
    email_b = _unique_email("trash_b")

    with TestClient(app) as client:
        try:
            _, token_a = _register_user(client, "Trash A", email_a)
            _, token_b = _register_user(client, "Trash B", email_b)
            headers_a = {"Authorization": f"Bearer {token_a}"}
            headers_b = {"Authorization": f"Bearer {token_b}"}

            drive_a1 = _connect_drive(
                client, fake_google, headers_a,
                code="tr-a1", sub="sub-tr-a1", email="trash.a1@gmail.com",
            )
            drive_b1 = _connect_drive(
                client, fake_google, headers_b,
                code="tr-b1", sub="sub-tr-b1", email="trash.b1@gmail.com",
            )

            up1 = client.post(
                "/api/v1/items/upload",
                headers=headers_a,
                data={"drive_id": str(drive_a1)},
                files={"file": ("restore_me.txt", b"hello", "text/plain")},
            )
            assert up1.status_code == 201
            item1_id = up1.json()["item_id"]

            up2 = client.post(
                "/api/v1/items/upload",
                headers=headers_a,
                data={"drive_id": str(drive_a1)},
                files={"file": ("delete_me.txt", b"bye", "text/plain")},
            )
            assert up2.status_code == 201
            item2_id = up2.json()["item_id"]

            up3 = client.post(
                "/api/v1/items/upload",
                headers=headers_a,
                data={"drive_id": str(drive_a1)},
                files={"file": ("empty_me.txt", b"gone", "text/plain")},
            )
            assert up3.status_code == 201
            item3_id = up3.json()["item_id"]

            up_b = client.post(
                "/api/v1/items/upload",
                headers=headers_b,
                data={"drive_id": str(drive_b1)},
                files={"file": ("secret_b.txt", b"secret", "text/plain")},
            )
            assert up_b.status_code == 201
            item_b_id = up_b.json()["item_id"]

            assert client.delete(f"/api/v1/items/{item1_id}", headers=headers_a).status_code == 200
            assert client.delete(f"/api/v1/items/{item2_id}", headers=headers_a).status_code == 200
            assert client.delete(f"/api/v1/items/{item3_id}", headers=headers_a).status_code == 200
            assert client.delete(f"/api/v1/items/{item_b_id}", headers=headers_b).status_code == 200

            listed = client.get("/api/v1/trash", headers=headers_a)
            assert listed.status_code == 200
            names = {item["nama_item"] for item in listed.json()["items"]}
            assert names == {"restore_me.txt", "delete_me.txt", "empty_me.txt"}

            # Cross-user isolation on trash endpoints
            assert client.post(f"/api/v1/trash/{item_b_id}/restore", headers=headers_a).status_code == 404
            assert client.delete(f"/api/v1/trash/{item_b_id}", headers=headers_a).status_code == 404

            # Restore item 1
            restored = client.post(f"/api/v1/trash/{item1_id}/restore", headers=headers_a)
            assert restored.status_code == 200
            assert restored.json()["trashed"] is False

            # Permanently delete item 2
            deleted = client.delete(f"/api/v1/trash/{item2_id}", headers=headers_a)
            assert deleted.status_code == 200

            # Empty trash (removes item 3)
            emptied = client.delete("/api/v1/trash", headers=headers_a)
            assert emptied.status_code == 200

            listed_after = client.get("/api/v1/trash", headers=headers_a)
            assert listed_after.status_code == 200
            assert listed_after.json()["items"] == []

            # User B's trashed item is still intact
            listed_b = client.get("/api/v1/trash", headers=headers_b)
            assert listed_b.status_code == 200
            assert [i["nama_item"] for i in listed_b.json()["items"]] == ["secret_b.txt"]
        finally:
            with client.app.state.db_pool.connection() as conn:
                with conn.cursor() as cur:
                    cur.execute("DELETE FROM users WHERE email IN (%s, %s)", (email_a, email_b))
                conn.commit()
