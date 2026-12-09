"""Automated tests for Milestone 5: Sharing, Collaborator Permissions, Invitations,
Folder Inheritance, and Strict Backend Authorization & Cross-User Isolation.
"""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timezone
from uuid import UUID

import psycopg
from fastapi.testclient import TestClient

from app.config import Settings, get_settings
from app.credentials.store import InMemoryCredentialStore, SecretBox
from app.main import create_app
from app.providers.google_drive_adapter import (
    GOOGLE_FOLDER_MIME_TYPE,
    RemoteDriveCapabilities,
    RemoteDriveItem,
)
from tests.test_drives_api import FakeGoogleOAuthProvider
from tests.test_files_api import (
    FakeCloudDriveAdapter,
    _connect_drive,
    _register_user,
    _unique_email,
)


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


def test_sharing_lifecycle_permissions_invitations_and_isolation():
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

    email_owner = _unique_email("m5_owner")
    email_collab = _unique_email("m5_collab")
    email_stranger = _unique_email("m5_stranger")

    with TestClient(app) as client:
        try:
            _, token_owner = _register_user(client, "Owner Satu", email_owner)
            _, token_collab = _register_user(client, "Kolaborator Dua", email_collab)
            _, token_stranger = _register_user(client, "Pengguna Tiga", email_stranger)

            h_owner = {"Authorization": f"Bearer {token_owner}"}
            h_collab = {"Authorization": f"Bearer {token_collab}"}
            h_stranger = {"Authorization": f"Bearer {token_stranger}"}

            drive_owner = _connect_drive(
                client,
                fake_google,
                h_owner,
                code="m5-owner-code",
                sub="sub-m5-owner",
                email="owner.drive@gmail.com",
            )

            now = datetime.now(timezone.utc)
            fake_adapter.seed_item(
                drive_owner,
                RemoteDriveItem(
                    provider_item_id="root-private-parent",
                    name="Rahasia Owner",
                    mime_type=GOOGLE_FOLDER_MIME_TYPE,
                    created_at=now,
                    updated_at=now,
                    parents=("root",),
                    capabilities=_full_caps(),
                ),
            )
            fake_adapter.seed_item(
                drive_owner,
                RemoteDriveItem(
                    provider_item_id="shared-folder-1",
                    name="Proyek Bersama",
                    mime_type=GOOGLE_FOLDER_MIME_TYPE,
                    created_at=now,
                    updated_at=now,
                    parents=("root-private-parent",),
                    capabilities=_full_caps(),
                ),
            )
            fake_adapter.seed_item(
                drive_owner,
                RemoteDriveItem(
                    provider_item_id="shared-file-1",
                    name="Proposal.pdf",
                    mime_type="application/pdf",
                    size_bytes=19,
                    created_at=now,
                    updated_at=now,
                    parents=("root",),
                    capabilities=_full_caps(),
                ),
                content=b"%PDF-1.4-proposal!!",
            )
            fake_adapter.seed_item(
                drive_owner,
                RemoteDriveItem(
                    provider_item_id="child-file-1",
                    name="Catatan.txt",
                    mime_type="text/plain",
                    size_bytes=12,
                    created_at=now,
                    updated_at=now,
                    parents=("shared-folder-1",),
                    capabilities=_full_caps(),
                ),
                content=b"hello collab",
            )

            # Sync Owner's root & nested folder so drive_items rows exist.
            root_list = client.get("/api/v1/items?refresh=true", headers=h_owner)
            assert root_list.status_code == 200
            by_pid = {i["provider_item_id"]: i for i in root_list.json()["items"]}
            private_parent_id = by_pid["root-private-parent"]["item_id"]
            single_file_id = by_pid["shared-file-1"]["item_id"]
            assert by_pid["shared-file-1"]["is_private"] is True

            nested_list = client.get(
                f"/api/v1/items?parent_item_id={private_parent_id}&refresh=true",
                headers=h_owner,
            )
            assert nested_list.status_code == 200
            shared_folder_id = nested_list.json()["items"][0]["item_id"]

            folder_children = client.get(
                f"/api/v1/items?parent_item_id={shared_folder_id}&refresh=true",
                headers=h_owner,
            )
            assert folder_children.status_code == 200
            child_file_id = folder_children.json()["items"][0]["item_id"]

            # 1. Validation & unauthorized share attempts
            assert (
                client.post(
                    "/api/v1/shares",
                    headers=h_collab,
                    json={
                        "item_id": single_file_id,
                        "recipient_email": email_stranger,
                        "permissions": ["view"],
                    },
                ).status_code
                == 404
            )
            assert (
                client.post(
                    "/api/v1/shares",
                    headers=h_owner,
                    json={
                        "item_id": single_file_id,
                        "recipient_email": "not-an-email",
                        "permissions": ["view"],
                    },
                ).status_code
                == 400
            )
            assert (
                client.post(
                    "/api/v1/shares",
                    headers=h_owner,
                    json={
                        "item_id": single_file_id,
                        "recipient_email": "missing.user@example.com",
                        "permissions": ["view"],
                    },
                ).status_code
                == 404
            )
            assert (
                client.post(
                    "/api/v1/shares",
                    headers=h_owner,
                    json={
                        "item_id": single_file_id,
                        "recipient_email": email_owner,
                        "permissions": ["view"],
                    },
                ).status_code
                == 400
            )
            # Single file cannot be granted upload/delete permissions
            assert (
                client.post(
                    "/api/v1/shares",
                    headers=h_owner,
                    json={
                        "item_id": single_file_id,
                        "recipient_email": email_collab,
                        "permissions": ["view", "upload"],
                    },
                ).status_code
                == 400
            )

            # 2. Owner shares single file (view) and folder (view)
            share_file_resp = client.post(
                "/api/v1/shares",
                headers=h_owner,
                json={
                    "item_id": single_file_id,
                    "recipient_email": email_collab,
                    "permissions": ["view"],
                },
            )
            assert share_file_resp.status_code == 201, share_file_resp.text
            file_share = share_file_resp.json()
            assert file_share["is_private"] is False
            file_member_id = file_share["members"][0]["member_id"]
            assert file_share["members"][0]["invitation_status"] == "pending"

            # Duplicate pending invite is rejected (409)
            dup_resp = client.post(
                f"/api/v1/shares/{file_share['share_id']}/members",
                headers=h_owner,
                json={"email": email_collab, "permissions": ["view"]},
            )
            assert dup_resp.status_code == 409

            share_folder_resp = client.post(
                "/api/v1/shares",
                headers=h_owner,
                json={
                    "item_id": shared_folder_id,
                    "recipient_email": email_collab,
                    "permissions": ["view"],
                },
            )
            assert share_folder_resp.status_code == 201, share_folder_resp.text
            folder_share = share_folder_resp.json()
            folder_share_id = folder_share["share_id"]
            folder_member_id = folder_share["members"][0]["member_id"]

            # Collaborator CANNOT access BEFORE accepting invitation
            assert (
                client.get(
                    f"/api/v1/items/{single_file_id}/download",
                    headers=h_collab,
                ).status_code
                == 404
            )
            assert (
                client.get(
                    f"/api/v1/items?parent_item_id={shared_folder_id}&refresh=true",
                    headers=h_collab,
                ).status_code
                == 404
            )
            assert client.get("/api/v1/shared-with-me", headers=h_collab).json() == []

            # 3. Collaborator views invitations, rejects file invite, accepts folder invite
            invs = client.get("/api/v1/invitations?status=pending", headers=h_collab)
            assert invs.status_code == 200
            assert len(invs.json()) == 2

            # Stranger cannot accept Collaborator's invitation
            assert (
                client.post(
                    f"/api/v1/invitations/{file_member_id}/accept",
                    headers=h_stranger,
                ).status_code
                == 404
            )

            rej = client.post(
                f"/api/v1/invitations/{file_member_id}/reject",
                headers=h_collab,
            )
            assert rej.status_code == 200
            assert rej.json()["invitation_status"] == "rejected"
            assert rej.json()["responded_at"] is not None

            # Re-invite after reject works cleanly and can be accepted
            reinv = client.post(
                f"/api/v1/shares/{file_share['share_id']}/members",
                headers=h_owner,
                json={"email": email_collab, "permissions": ["view"]},
            )
            assert reinv.status_code == 201
            assert reinv.json()["invitation_status"] == "pending"
            assert (
                client.post(
                    f"/api/v1/invitations/{file_member_id}/accept",
                    headers=h_collab,
                ).status_code
                == 200
            )
            assert (
                client.post(
                    f"/api/v1/invitations/{folder_member_id}/accept",
                    headers=h_collab,
                ).status_code
                == 200
            )

            # 4. Shared With Me shows both accepted items
            swm = client.get("/api/v1/shared-with-me", headers=h_collab)
            assert swm.status_code == 200
            swm_items = swm.json()
            assert len(swm_items) == 2
            swm_by_id = {x["item_id"]: x for x in swm_items}
            assert swm_by_id[single_file_id]["owner_email"] == email_owner
            assert swm_by_id[single_file_id]["permissions"] == ["view"]

            # 5. View-only Collaborator: can list, download, bounded breadcrumbs; CANNOT upload/delete/rename/move/share
            collab_children = client.get(
                f"/api/v1/items?parent_item_id={shared_folder_id}&refresh=true",
                headers=h_collab,
            )
            assert collab_children.status_code == 200
            assert collab_children.json()["items"][0]["nama_item"] == "Catatan.txt"
            assert collab_children.json()["items"][0]["capabilities"]["can_rename"] is False

            # Breadcrumbs stop at shared_folder_id (never expose "Rahasia Owner"!)
            crumbs = client.get(
                f"/api/v1/items/{shared_folder_id}/breadcrumbs",
                headers=h_collab,
            )
            assert crumbs.status_code == 200
            crumb_names = [c["nama_item"] for c in crumbs.json()]
            assert crumb_names == ["Proyek Bersama"]
            assert "Rahasia Owner" not in crumb_names

            dl = client.get(
                f"/api/v1/items/{child_file_id}/download",
                headers=h_collab,
            )
            assert dl.status_code == 200
            assert dl.content == b"hello collab"

            # Zero-drive Collaborator can search accepted shared items & descendants
            collab_search = client.get("/api/v1/search?q=Catatan", headers=h_collab)
            assert collab_search.status_code == 200
            assert [x["nama_item"] for x in collab_search.json()["items"]] == [
                "Catatan.txt"
            ]

            # Denied operations for view-only collaborator
            assert (
                client.post(
                    "/api/v1/items/upload",
                    headers=h_collab,
                    data={"parent_item_id": shared_folder_id},
                    files={"file": ("blocked.txt", b"nope", "text/plain")},
                ).status_code
                == 403
            )
            assert (
                client.delete(
                    f"/api/v1/items/{child_file_id}",
                    headers=h_collab,
                ).status_code
                == 403
            )
            assert (
                client.patch(
                    f"/api/v1/items/{child_file_id}",
                    headers=h_collab,
                    json={"name": "Hacked.txt"},
                ).status_code
                == 403
            )
            assert (
                client.post(
                    f"/api/v1/items/{child_file_id}/move",
                    headers=h_collab,
                    json={"destination_parent_item_id": None},
                ).status_code
                == 403
            )

            # Stranger gets 404 on every item/share endpoint (no IDOR)
            assert (
                client.get(
                    f"/api/v1/items/{child_file_id}/download",
                    headers=h_stranger,
                ).status_code
                == 404
            )
            assert (
                client.get(
                    f"/api/v1/shares/{folder_share_id}",
                    headers=h_stranger,
                ).status_code
                == 404
            )

            # 6. Owner upgrades Collaborator to view + upload -> Collaborator can upload into shared folder
            up_perm = client.patch(
                f"/api/v1/shares/{folder_share_id}/members/{folder_member_id}",
                headers=h_owner,
                json={"permissions": ["view", "upload"]},
            )
            assert up_perm.status_code == 200
            assert up_perm.json()["permissions"] == ["view", "upload"]

            upload_resp = client.post(
                "/api/v1/items/upload",
                headers=h_collab,
                data={"parent_item_id": shared_folder_id},
                files={"file": ("uploaded_by_collab.txt", b"collab upload!", "text/plain")},
            )
            assert upload_resp.status_code == 201, upload_resp.text
            uploaded_child_id = upload_resp.json()["item_id"]
            assert upload_resp.json()["drive_id"] == str(drive_owner)

            # Still cannot delete without delete permission
            assert (
                client.delete(
                    f"/api/v1/items/{uploaded_child_id}",
                    headers=h_collab,
                ).status_code
                == 403
            )

            # 7. Owner grants delete -> Collaborator can delete child, CANNOT delete shared root folder
            del_perm = client.patch(
                f"/api/v1/shares/{folder_share_id}/members/{folder_member_id}",
                headers=h_owner,
                json={"permissions": ["view", "upload", "delete"]},
            )
            assert del_perm.status_code == 200
            assert (
                client.delete(
                    f"/api/v1/items/{shared_folder_id}",
                    headers=h_collab,
                ).status_code
                == 403
            )
            assert (
                client.delete(
                    f"/api/v1/items/{uploaded_child_id}",
                    headers=h_collab,
                ).status_code
                == 200
            )

            # 8. Owner revokes share / sets Privat -> Collaborator immediately loses access
            priv_resp = client.patch(
                f"/api/v1/items/{shared_folder_id}/sharing-status",
                headers=h_owner,
                json={"is_private": True},
            )
            assert priv_resp.status_code == 200
            assert priv_resp.json()["is_private"] is True
            assert priv_resp.json()["active_share"] is None

            assert (
                client.get(
                    f"/api/v1/items?parent_item_id={shared_folder_id}&refresh=true",
                    headers=h_collab,
                ).status_code
                == 404
            )
            assert (
                client.get(
                    f"/api/v1/items/{child_file_id}/download",
                    headers=h_collab,
                ).status_code
                == 404
            )

            # Removing single file's collaborator auto-restores file to Privat
            rem = client.delete(
                f"/api/v1/shares/{file_share['share_id']}/members/{file_member_id}",
                headers=h_owner,
            )
            assert rem.status_code == 200
            file_status = client.get(
                f"/api/v1/items/{single_file_id}/share",
                headers=h_owner,
            )
            assert file_status.status_code == 200
            assert file_status.json()["is_private"] is True
            assert client.get("/api/v1/shared-with-me", headers=h_collab).json() == []
            assert (
                client.get("/api/v1/search?q=Catatan", headers=h_collab).json()[
                    "items"
                ]
                == []
            )
        finally:
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "DELETE FROM users WHERE email = ANY(%s)",
                        ([email_owner, email_collab, email_stranger],),
                    )
                conn.commit()
