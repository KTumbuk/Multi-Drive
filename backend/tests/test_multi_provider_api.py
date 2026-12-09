"""Automated tests for Milestone 8: Multi-Cloud Provider Expansion (Google Drive, OneDrive, Dropbox).

Verifies:
- RcloneRunner per-provider isolated env (`drive`, `onedrive`, `dropbox`), path validation, and secret redaction.
- Common `CloudProviderRegistry` dispatching to `HybridGoogleDriveAdapter`, `OneDriveAdapter`, and `DropboxAdapter`.
- Multi-provider OAuth linking, multiple accounts per provider, reauthorization, disconnect, and strict cross-user isolation.
- Unified File Explorer operations across Google Drive, OneDrive, and Dropbox (list, folder nav, upload, download, rename, move, cross-provider move rejection, trash, search).
- Per-account Capacity Dashboard (no pooling, unknown quota never 0).
- Sharing & Collaboration + Guest Download System + Activity History across OneDrive and Dropbox.
- Revoked token on one OneDrive/Dropbox account isolates `needs_auth` without breaking other accounts.
"""

from __future__ import annotations

import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import UUID, uuid4

import psycopg
import pytest
from fastapi.testclient import TestClient

from app.config import (
    DropboxOAuthSettings,
    GoogleOAuthSettings,
    OneDriveOAuthSettings,
    Settings,
    get_settings,
)
from app.credentials.store import InMemoryCredentialStore, ProviderOAuthCredentials, SecretBox
from app.main import create_app
from app.providers.google_drive_adapter import RemoteDriveCapabilities, RemoteDriveItem
from app.providers.oauth_base import (
    PROVIDER_DROPBOX,
    PROVIDER_ONEDRIVE,
    CloudOAuthProvider,
    OAuthRevokedError,
    OAuthTokenBundle,
    VerifiedProviderIdentity,
)
from app.providers.provider_registry import (
    CloudProviderRegistry,
    DropboxAdapter,
    OneDriveAdapter,
)
from app.providers.rclone_runner import (
    IsolatedDriveContext,
    RcloneError,
    RcloneQuotaInfo,
    RcloneRunner,
    sanitize_rclone_stderr,
    validate_remote_path,
)
from tests.test_drives_api import FakeGoogleOAuthProvider
from tests.test_files_api import (
    FakeCloudDriveAdapter,
    _connect_drive,
    _register_user,
    _unique_email,
)


class FakeCloudOAuthProvider(CloudOAuthProvider):
    """Deterministic server-side OAuth fake for OneDrive and Dropbox."""

    def __init__(self, provider: str) -> None:
        self._provider = provider
        self.configured = True
        self.codes: dict[str, tuple[OAuthTokenBundle, VerifiedProviderIdentity]] = {}
        self.revoked_refresh_tokens: set[str] = set()

    @property
    def provider_key(self) -> str:
        return self._provider

    @property
    def is_configured(self) -> bool:
        return self.configured

    @property
    def public_callback_uri(self) -> str | None:
        return None

    def register_code(
        self,
        code: str,
        *,
        remote_account_id: str,
        email: str,
        display_name: str,
        access_token: str,
        refresh_token: str,
        kapasitas_total: int | None = None,
        kapasitas_terpakai: int | None = None,
        provider_metadata: dict[str, str] | None = None,
    ) -> None:
        bundle = OAuthTokenBundle(
            access_token=access_token,
            refresh_token=refresh_token,
            expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
            token_type="Bearer",
            scopes=("offline_access", "files"),
        )
        identity = VerifiedProviderIdentity(
            remote_account_id=remote_account_id,
            account_email=email,
            display_name=display_name,
            kapasitas_total=kapasitas_total,
            kapasitas_terpakai=kapasitas_terpakai,
            provider_metadata=dict(provider_metadata or {}),
        )
        self.codes[code] = (bundle, identity)

    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        return f"https://oauth.example/{self._provider}?state={state}&challenge={code_challenge}&redirect_uri={redirect_uri}"

    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> OAuthTokenBundle:
        del redirect_uri, code_verifier
        return self.codes[code][0]

    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> OAuthTokenBundle:
        if refresh_token in self.revoked_refresh_tokens:
            raise OAuthRevokedError(f"Otorisasi {self._provider} dicabut.")
        return OAuthTokenBundle(
            access_token=f"refreshed-{refresh_token}",
            refresh_token=refresh_token,
            expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
            token_type="Bearer",
            scopes=previous_scopes,
        )

    def fetch_verified_identity(self, *, access_token: str) -> VerifiedProviderIdentity:
        for bundle, ident in self.codes.values():
            if bundle.access_token == access_token or f"refreshed-{bundle.refresh_token}" == access_token:
                return ident
        raise OAuthRevokedError("Token akses tidak valid.")

    def revoke_token(self, *, token: str) -> None:
        del token


class FakePathRcloneRunner(RcloneRunner):
    """In-memory path-based rclone runner exercising OneDriveAdapter & DropboxAdapter."""

    def __init__(self) -> None:
        super().__init__()
        self.items_by_drive: dict[UUID, dict[str, dict]] = {}
        self.bytes_by_drive_path: dict[tuple[UUID, str], bytes] = {}
        self.quotas_by_drive: dict[UUID, RcloneQuotaInfo] = {}
        self.revoked_drives: set[UUID] = set()

    def seed_dir(self, drive_id: UUID, remote_path: str, *, item_id: str | None = None) -> None:
        clean = validate_remote_path(remote_path)
        name = clean.rsplit("/", 1)[-1]
        self.items_by_drive.setdefault(drive_id, {})[clean] = {
            "Path": clean,
            "Name": name,
            "Size": -1,
            "MimeType": "inode/directory",
            "ModTime": datetime.now(timezone.utc).isoformat(),
            "IsDir": True,
            "ID": item_id or f"id:{clean}",
        }

    def seed_file(
        self,
        drive_id: UUID,
        remote_path: str,
        *,
        content: bytes,
        mime_type: str = "application/pdf",
        item_id: str | None = None,
    ) -> None:
        clean = validate_remote_path(remote_path)
        name = clean.rsplit("/", 1)[-1]
        self.items_by_drive.setdefault(drive_id, {})[clean] = {
            "Path": clean,
            "Name": name,
            "Size": len(content),
            "MimeType": mime_type,
            "ModTime": datetime.now(timezone.utc).isoformat(),
            "IsDir": False,
            "ID": item_id or f"id:{clean}",
        }
        self.bytes_by_drive_path[(drive_id, clean)] = content

    def _check_auth(self, ctx: IsolatedDriveContext) -> None:
        if ctx.drive_id in self.revoked_drives:
            raise RcloneError(
                f"Otorisasi {ctx.effective_provider} dicabut.",
                code="oauth_revoked",
                status_code=401,
                requires_reauth=True,
            )

    def about(self, ctx: IsolatedDriveContext) -> RcloneQuotaInfo:
        self._check_auth(ctx)
        return self.quotas_by_drive.get(
            ctx.drive_id,
            RcloneQuotaInfo(kapasitas_total=None, kapasitas_terpakai=None),
        )

    def lsjson_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        remote_path: str | None = None,
        dirs_only: bool = False,
        recursive: bool = False,
    ) -> list[dict]:
        self._check_auth(ctx)
        base = validate_remote_path(remote_path)
        prefix = f"{base}/" if base else ""
        entries: list[dict] = []
        for path, entry in self.items_by_drive.get(ctx.drive_id, {}).items():
            if prefix and not path.startswith(prefix):
                continue
            rel = path[len(prefix):] if prefix else path
            if not rel:
                continue
            if not recursive and "/" in rel:
                continue
            if dirs_only and not entry["IsDir"]:
                continue
            entries.append(dict(entry))
        return entries

    def mkdir_path(self, ctx: IsolatedDriveContext, *, remote_path: str) -> None:
        self._check_auth(ctx)
        self.seed_dir(ctx.drive_id, remote_path)

    def upload_file_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        local_path: Path,
        remote_path: str,
    ) -> None:
        self._check_auth(ctx)
        data = local_path.read_bytes()
        self.seed_file(ctx.drive_id, remote_path, content=data, mime_type="text/plain")

    def stream_download_remote_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        remote_path: str,
        chunk_size: int = 65536,
    ):
        self._check_auth(ctx)
        clean = validate_remote_path(remote_path)
        data = self.bytes_by_drive_path.get((ctx.drive_id, clean))
        if data is None:
            raise RcloneError("File tidak ditemukan.", code="remote_not_found", status_code=404)
        for idx in range(0, len(data), chunk_size):
            yield data[idx : idx + chunk_size]

    def moveto_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        src_remote_path: str,
        dst_remote_path: str,
    ) -> None:
        self._check_auth(ctx)
        src = validate_remote_path(src_remote_path)
        dst = validate_remote_path(dst_remote_path)
        drive_map = self.items_by_drive.get(ctx.drive_id, {})
        if src not in drive_map:
            raise RcloneError("Item sumber tidak ditemukan.", code="remote_not_found", status_code=404)

        updates: list[tuple[str, str]] = [(src, dst)]
        if drive_map[src]["IsDir"]:
            prefix = f"{src}/"
            for existing_path in list(drive_map.keys()):
                if existing_path.startswith(prefix):
                    updates.append((existing_path, f"{dst}/{existing_path[len(prefix):]}"))

        for old_p, new_p in updates:
            entry = drive_map.pop(old_p)
            entry["Path"] = new_p
            entry["Name"] = new_p.rsplit("/", 1)[-1]
            drive_map[new_p] = entry
            if (ctx.drive_id, old_p) in self.bytes_by_drive_path:
                self.bytes_by_drive_path[(ctx.drive_id, new_p)] = self.bytes_by_drive_path.pop(
                    (ctx.drive_id, old_p)
                )

    def delete_path(
        self,
        ctx: IsolatedDriveContext,
        *,
        remote_path: str,
        is_dir: bool,
    ) -> None:
        self._check_auth(ctx)
        clean = validate_remote_path(remote_path)
        drive_map = self.items_by_drive.get(ctx.drive_id, {})
        drive_map.pop(clean, None)
        self.bytes_by_drive_path.pop((ctx.drive_id, clean), None)
        if is_dir:
            prefix = f"{clean}/"
            for p in [k for k in drive_map if k.startswith(prefix)]:
                drive_map.pop(p, None)
                self.bytes_by_drive_path.pop((ctx.drive_id, p), None)


def _connect_provider(
    client: TestClient,
    oauth_fake: FakeCloudOAuthProvider,
    headers: dict[str, str],
    *,
    provider: str,
    code: str,
    remote_account_id: str,
    email: str,
    display_name: str,
    kapasitas_total: int | None = None,
    kapasitas_terpakai: int | None = None,
    provider_metadata: dict[str, str] | None = None,
) -> UUID:
    oauth_fake.register_code(
        code,
        remote_account_id=remote_account_id,
        email=email,
        display_name=display_name,
        access_token=f"at-{code}",
        refresh_token=f"rt-{code}",
        kapasitas_total=kapasitas_total,
        kapasitas_terpakai=kapasitas_terpakai,
        provider_metadata=provider_metadata,
    )
    start = client.post(
        f"/api/v1/drives/{provider}/connect",
        headers=headers,
        json={"redirect_uri": "http://127.0.0.1:46011/oauth2callback"},
    )
    assert start.status_code == 200, start.text
    done = client.post(
        f"/api/v1/drives/{provider}/callback",
        headers=headers,
        json={"state": start.json()["state"], "code": code},
    )
    assert done.status_code == 200, done.text
    return UUID(done.json()["account"]["drive_id"])


def test_rclone_runner_multi_provider_env_and_path_validation():
    runner = RcloneRunner()
    assert validate_remote_path("/Folder A/File.pdf/") == "Folder A/File.pdf"
    with pytest.raises(RcloneError):
        validate_remote_path("../secret")
    with pytest.raises(RcloneError):
        validate_remote_path("Folder/-badflag")

    assert "[REDACTED]" in sanitize_rclone_stderr("token sl.B1234567890abcdef failed")

    drive_id = uuid4()
    od_ctx = IsolatedDriveContext(
        drive_id=drive_id,
        account_email="user@outlook.com",
        provider=PROVIDER_ONEDRIVE,
        client_id="ms-client",
        client_secret="ms-secret",
        provider_metadata={"drive_id": "od-drive-99", "drive_type": "personal"},
        credentials=ProviderOAuthCredentials(
            provider=PROVIDER_ONEDRIVE,
            remote_account_id="od-sub",
            access_token="od-at",
            refresh_token="od-rt",
            expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
        ),
    )
    od_env = runner._build_isolated_env(od_ctx)
    r_upper = od_ctx.remote_name.upper()
    assert od_env[f"RCLONE_CONFIG_{r_upper}_TYPE"] == "onedrive"
    assert od_env[f"RCLONE_CONFIG_{r_upper}_DRIVE_ID"] == "od-drive-99"
    assert od_env[f"RCLONE_CONFIG_{r_upper}_DRIVE_TYPE"] == "personal"
    assert json.loads(od_env[f"RCLONE_CONFIG_{r_upper}_TOKEN"])["access_token"] == "od-at"

    dbx_ctx = IsolatedDriveContext(
        drive_id=drive_id,
        account_email="user@dropbox.com",
        provider=PROVIDER_DROPBOX,
        client_id="dbx-client",
        client_secret="dbx-secret",
        credentials=ProviderOAuthCredentials(
            provider=PROVIDER_DROPBOX,
            remote_account_id="dbx-sub",
            access_token="sl.dbx-at",
            refresh_token="dbx-rt",
            expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
        ),
    )
    dbx_env = runner._build_isolated_env(dbx_ctx)
    assert dbx_env[f"RCLONE_CONFIG_{r_upper}_TYPE"] == "dropbox"
    assert f"RCLONE_CONFIG_{r_upper}_DRIVE_ID" not in dbx_env


def test_multi_provider_unified_explorer_capacity_sharing_guest_and_isolation():
    base = get_settings()
    test_settings = Settings(
        database_url=base.database_url,
        app_host=base.app_host,
        app_port=base.app_port,
        session_ttl_hours=base.session_ttl_hours,
        login_rate_limit_per_min=100,
        register_rate_limit_per_min=100,
        public_base_url="https://pristine-manila-expire.ngrok-free.dev",
        google_oauth=GoogleOAuthSettings(client_id="g-id", client_secret="g-sec"),
        onedrive_oauth=OneDriveOAuthSettings(client_id="od-id", client_secret="od-sec"),
        dropbox_oauth=DropboxOAuthSettings(client_id="dbx-id", client_secret="dbx-sec"),
    )
    box = SecretBox(os.urandom(32))
    cred_store = InMemoryCredentialStore(box)
    fake_google_oauth = FakeGoogleOAuthProvider()
    fake_onedrive_oauth = FakeCloudOAuthProvider(PROVIDER_ONEDRIVE)
    fake_dropbox_oauth = FakeCloudOAuthProvider(PROVIDER_DROPBOX)

    google_adapter = FakeCloudDriveAdapter()
    path_rclone = FakePathRcloneRunner()
    registry = CloudProviderRegistry(
        google_adapter=google_adapter,
        onedrive_adapter=OneDriveAdapter(rclone_runner=path_rclone),
        dropbox_adapter=DropboxAdapter(rclone_runner=path_rclone),
    )

    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=cred_store,
        google_provider=fake_google_oauth,
        onedrive_provider=fake_onedrive_oauth,
        dropbox_provider=fake_dropbox_oauth,
        drive_adapter=registry,
    )

    email_a = _unique_email("m8_user_a")
    email_b = _unique_email("m8_user_b")

    with TestClient(app) as client:
        try:
            _, token_a = _register_user(client, "User A M8", email_a)
            headers_a = {"Authorization": f"Bearer {token_a}"}
            _, token_b = _register_user(client, "User B M8", email_b)
            headers_b = {"Authorization": f"Bearer {token_b}"}

            # 1. Provider catalog endpoint lists Google Drive, OneDrive, and Dropbox with capabilities.
            providers_resp = client.get("/api/v1/drives/providers", headers=headers_a)
            assert providers_resp.status_code == 200, providers_resp.text
            prov_map = {p["provider"]: p for p in providers_resp.json()["providers"]}
            assert set(prov_map.keys()) == {"google_drive", "onedrive", "dropbox"}
            assert prov_map["onedrive"]["configured"] is True
            assert prov_map["dropbox"]["configured"] is True
            assert prov_map["onedrive"]["capabilities"]["supports_workspace_export"] is False

            # 2. User A connects 1 Google Drive, 2 OneDrive accounts, and 1 Dropbox account.
            g_id = _connect_drive(
                client,
                fake_google_oauth,
                headers_a,
                code="g-a-1",
                sub="sub-ga-1",
                email="personal@gmail.com",
            )
            od_id_1 = _connect_provider(
                client,
                fake_onedrive_oauth,
                headers_a,
                provider="onedrive",
                code="od-a-1",
                remote_account_id="od-sub-1",
                email="personal@outlook.com",
                display_name="OneDrive Personal",
                kapasitas_total=5368709120,
                kapasitas_terpakai=1073741824,
                provider_metadata={"drive_id": "od-d-1", "drive_type": "personal"},
            )
            od_id_2 = _connect_provider(
                client,
                fake_onedrive_oauth,
                headers_a,
                provider="onedrive",
                code="od-a-2",
                remote_account_id="od-sub-2",
                email="campus@outlook.com",
                display_name="OneDrive Campus",
                kapasitas_total=None,
                kapasitas_terpakai=None,
                provider_metadata={"drive_id": "od-d-2", "drive_type": "business"},
            )
            dbx_id = _connect_provider(
                client,
                fake_dropbox_oauth,
                headers_a,
                provider="dropbox",
                code="dbx-a-1",
                remote_account_id="dbx-sub-1",
                email="work@dropbox.com",
                display_name="Dropbox Personal",
                kapasitas_total=2147483648,
                kapasitas_terpakai=536870912,
            )

            # User B cannot access or disconnect User A's OneDrive/Dropbox accounts.
            assert client.get(f"/api/v1/drives/{od_id_1}", headers=headers_b).status_code == 404
            assert client.delete(f"/api/v1/drives/{dbx_id}", headers=headers_b).status_code == 404

            # Seed initial items across Google Drive, OneDrive, and Dropbox.
            google_adapter.seed_item(
                g_id,
                RemoteDriveItem(
                    provider_item_id="g-file-1",
                    name="GoogleDoc.pdf",
                    mime_type="application/pdf",
                    size_bytes=120,
                    parents=("root",),
                    capabilities=RemoteDriveCapabilities(
                        can_edit=True,
                        can_rename=True,
                        can_trash=True,
                        can_move_item_within_drive=True,
                        can_download=True,
                    ),
                ),
                content=b"google-bytes",
            )
            path_rclone.seed_file(
                od_id_1,
                "OneDrive_Report.txt",
                content=b"onedrive-report-bytes",
                mime_type="text/plain",
                item_id="od-item-1",
            )
            path_rclone.seed_dir(od_id_1, "ProyekOD", item_id="od-dir-1")
            path_rclone.seed_file(
                dbx_id,
                "Dropbox_Brief.txt",
                content=b"dropbox-brief-bytes",
                mime_type="text/plain",
                item_id="dbx-item-1",
            )
            path_rclone.quotas_by_drive[od_id_1] = RcloneQuotaInfo(5368709120, 1073741824)
            path_rclone.quotas_by_drive[dbx_id] = RcloneQuotaInfo(2147483648, 536870912)

            # 3. Unified File Explorer listing & cross-provider search.
            listed = client.get("/api/v1/items?refresh=true", headers=headers_a)
            assert listed.status_code == 200, listed.text
            by_name = {item["nama_item"]: item for item in listed.json()["items"]}
            assert by_name["GoogleDoc.pdf"]["provider"] == "google_drive"
            assert by_name["OneDrive_Report.txt"]["provider"] == "onedrive"
            assert by_name["Dropbox_Brief.txt"]["provider"] == "dropbox"

            # Upload directly to Dropbox account, then download & verify bytes.
            up_resp = client.post(
                "/api/v1/items/upload",
                headers=headers_a,
                data={"drive_id": str(dbx_id), "filename": "Catatan_Dropbox.txt"},
                files={"file": ("Catatan_Dropbox.txt", b"isi-catatan-dbx", "text/plain")},
            )
            assert up_resp.status_code == 201, up_resp.text
            dbx_uploaded_id = up_resp.json()["item_id"]
            assert up_resp.json()["provider"] == "dropbox"

            dl_dbx = client.get(f"/api/v1/items/{dbx_uploaded_id}/download", headers=headers_a)
            assert dl_dbx.status_code == 200
            assert dl_dbx.content == b"isi-catatan-dbx"

            # Create folder in OneDrive, move OneDrive_Report.txt into it, rename it, then search.
            od_item_id = by_name["OneDrive_Report.txt"]["item_id"]
            od_folder_id = by_name["ProyekOD"]["item_id"]

            # Cross-provider move MUST be rejected (400).
            cross_move = client.post(
                f"/api/v1/items/{od_item_id}/move",
                headers=headers_a,
                json={"destination_parent_item_id": dbx_uploaded_id},
            )
            assert cross_move.status_code == 400

            moved_od = client.post(
                f"/api/v1/items/{od_item_id}/move",
                headers=headers_a,
                json={"destination_parent_item_id": od_folder_id},
            )
            assert moved_od.status_code == 200, moved_od.text

            renamed_od = client.patch(
                f"/api/v1/items/{od_item_id}",
                headers=headers_a,
                json={"name": "OneDrive_Final.txt"},
            )
            assert renamed_od.status_code == 200, renamed_od.text
            assert renamed_od.json()["nama_item"] == "OneDrive_Final.txt"

            search_resp = client.get("/api/v1/search?q=Final", headers=headers_a)
            assert search_resp.status_code == 200
            assert any(i["nama_item"] == "OneDrive_Final.txt" for i in search_resp.json()["items"])

            # 4. Capacity Dashboard shows 4 separate drives; od_id_2 unknown quota is NOT 0.
            cap_resp = client.get("/api/v1/drives/capacity", headers=headers_a)
            assert cap_resp.status_code == 200, cap_resp.text
            cap_by_id = {d["drive_id"]: d for d in cap_resp.json()["drives"]}
            assert len(cap_by_id) == 4
            assert cap_by_id[str(od_id_1)]["provider_label"] == "Microsoft OneDrive"
            assert cap_by_id[str(dbx_id)]["provider_label"] == "Dropbox"
            assert cap_by_id[str(od_id_2)]["kapasitas_total"] is None
            assert cap_by_id[str(od_id_2)]["quota_status"] == "unavailable"

            # 5. Sharing & Guest Download System work seamlessly on OneDrive & Dropbox files!
            share_resp = client.post(
                "/api/v1/shares",
                headers=headers_a,
                json={
                    "item_id": dbx_uploaded_id,
                    "recipient_email": email_b,
                    "permissions": ["view"],
                },
            )
            assert share_resp.status_code == 201, share_resp.text
            member_id = share_resp.json()["members"][0]["member_id"]
            assert (
                client.post(
                    f"/api/v1/invitations/{member_id}/accept", headers=headers_b
                ).status_code
                == 200
            )
            collab_dl = client.get(
                f"/api/v1/items/{dbx_uploaded_id}/download", headers=headers_b
            )
            assert collab_dl.status_code == 200
            assert collab_dl.content == b"isi-catatan-dbx"

            # Guest Download on OneDrive_Final.txt (after move + rename!).
            guest_link = client.post(
                "/api/v1/guest-links",
                headers=headers_a,
                json={"item_id": od_item_id, "batas_unduhan": 2},
            )
            assert guest_link.status_code == 201, guest_link.text
            raw_token = guest_link.json()["public_url"].rsplit("/guest/", 1)[-1]
            claim_resp = client.post(
                f"/api/v1/public/guest-links/{raw_token}/claim",
                json={"nama_guest": "Guest OneDrive", "idempotency_key": f"idem-{uuid4()}"},
            )
            assert claim_resp.status_code == 200, claim_resp.text
            guest_dl = client.get(
                f"/api/v1/public/guest-links/{raw_token}/download",
                headers={"X-Guest-Claim-Token": claim_resp.json()["claim_token"]},
            )
            assert guest_dl.status_code == 200
            assert guest_dl.content == b"onedrive-report-bytes"

            # 6. Revoked OAuth on od_id_2 isolates `needs_auth` without breaking od_id_1 or dbx_id.
            fake_onedrive_oauth.revoked_refresh_tokens.add("rt-od-a-2")
            path_rclone.revoked_drives.add(od_id_2)
            verify_od2 = client.post(f"/api/v1/drives/{od_id_2}/verify", headers=headers_a)
            assert verify_od2.status_code == 200
            assert verify_od2.json()["connection_status"] in ("needs_auth", "connected")
            # Force refresh failure via expired token -> needs_auth
            creds_od2 = cred_store.load(f"cred_onedrive_{od_id_2.hex}")
            assert creds_od2 is not None
            cred_store.save(
                f"cred_onedrive_{od_id_2.hex}",
                ProviderOAuthCredentials(
                    provider=PROVIDER_ONEDRIVE,
                    remote_account_id="od-sub-2",
                    access_token="expired-od2",
                    refresh_token="rt-od-a-2",
                    expires_at=datetime.now(timezone.utc) - timedelta(minutes=10),
                ),
            )
            verify_od2_expired = client.post(f"/api/v1/drives/{od_id_2}/verify", headers=headers_a)
            assert verify_od2_expired.status_code == 200
            assert verify_od2_expired.json()["connection_status"] == "needs_auth"
            assert client.get(f"/api/v1/drives/{od_id_1}", headers=headers_a).json()["connection_status"] == "connected"

            # 7. Activity History shows Indonesian provider labels (`Microsoft OneDrive`, `Dropbox`).
            act_resp = client.get("/api/v1/activities?category=drive", headers=headers_a)
            assert act_resp.status_code == 200
            descriptions = " | ".join(a["description"] for a in act_resp.json()["items"])
            assert "Microsoft OneDrive" in descriptions
            assert "Dropbox" in descriptions
        finally:
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "DELETE FROM users WHERE email IN (%s, %s)",
                        (email_a, email_b),
                    )
                conn.commit()
