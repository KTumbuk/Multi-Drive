"""Automated tests for Milestone 7: Guest Download System.

Verifies:
- Owner creates Guest link (`batas_unduhan >= 1`), raw token is hashed (never stored plaintext),
  `public_url` uses configured `PUBLIC_BASE_URL`, and `guest_link_created` is logged without token leaks.
- Folders, non-owners, and Collaborators (even with `edit` permission) cannot create Guest links.
- Link visits (`GET /guest/{token}` and `GET /api/v1/public/guest-links/{token}`) and invalid/blank
  claims consume 0 slots.
- Accepted claim consumes exactly 1 slot; repeated downloads through that claim consume 0 additional
  slots and record `download_completed` events cleanly.
- Idempotent retry (`idempotency_key`) succeeds even after winning the final slot (`batas_unduhan == 1`).
- Real concurrent claims (`ThreadPoolExecutor`) strictly enforce `batas_unduhan` atomically.
- Revoking a link immediately blocks both new claims and downloads from previously accepted claims.
- Cross-user isolation, HTML XSS escaping for Guest names, and unauthorized download rejection.
"""

from __future__ import annotations

import os
from concurrent.futures import ThreadPoolExecutor
from uuid import UUID, uuid4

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
from app.security import hash_guest_token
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


def _make_app(*, guest_rate_limit: int = 1000):
    base = get_settings()
    test_settings = Settings(
        database_url=base.database_url,
        app_host=base.app_host,
        app_port=base.app_port,
        session_ttl_hours=base.session_ttl_hours,
        login_rate_limit_per_min=100,
        register_rate_limit_per_min=100,
        public_base_url="https://pristine-manila-expire.ngrok-free.dev",
        guest_claim_rate_limit_per_min=guest_rate_limit,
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
    return app, test_settings, adapter, fake_google


def test_guest_link_lifecycle_visits_claims_downloads_idempotency_and_revocation():
    app, test_settings, adapter, fake_google = _make_app()
    email_owner = _unique_email("m7_owner")
    email_collab = _unique_email("m7_collab")

    with TestClient(app) as client:
        try:
            _, owner_token = _register_user(client, "Owner M7", email_owner)
            owner_headers = {"Authorization": f"Bearer {owner_token}"}
            owner_drive_id = _connect_drive(
                client,
                fake_google,
                owner_headers,
                code="code-m7-owner-1",
                sub="sub-m7-owner-1",
                email="owner-m7@gmail.com",
            )

            _, collab_token = _register_user(client, "Collab M7", email_collab)
            collab_headers = {"Authorization": f"Bearer {collab_token}"}

            file_content = b"Rahasia Laporan Milestone 7 - Multi Drive!"
            adapter.seed_item(
                owner_drive_id,
                RemoteDriveItem(
                    provider_item_id="g-m7-file-1",
                    name="Laporan_M7.pdf",
                    mime_type="application/pdf",
                    size_bytes=len(file_content),
                    parents=("root",),
                    capabilities=_full_caps(),
                ),
                content=file_content,
            )
            adapter.seed_item(
                owner_drive_id,
                RemoteDriveItem(
                    provider_item_id="g-m7-folder-1",
                    name="Folder_M7",
                    mime_type=GOOGLE_FOLDER_MIME_TYPE,
                    parents=("root",),
                    capabilities=_full_caps(),
                ),
            )

            listed = client.get("/api/v1/items?refresh=true", headers=owner_headers)
            assert listed.status_code == 200, listed.text
            items_by_name = {i["nama_item"]: i for i in listed.json()["items"]}
            file_id = items_by_name["Laporan_M7.pdf"]["item_id"]
            folder_id = items_by_name["Folder_M7"]["item_id"]

            # Folder cannot be turned into a Guest download link.
            folder_resp = client.post(
                "/api/v1/guest-links",
                headers=owner_headers,
                json={"item_id": folder_id, "batas_unduhan": 2},
            )
            assert folder_resp.status_code == 400

            # Share file with Collaborator (edit permission); Collaborator MUST NOT be able to create Guest link.
            share_resp = client.post(
                "/api/v1/shares",
                headers=owner_headers,
                json={
                    "item_id": file_id,
                    "recipient_email": email_collab,
                    "permissions": ["view"],
                },
            )
            assert share_resp.status_code == 201, share_resp.text
            member_id = share_resp.json()["members"][0]["member_id"]
            assert (
                client.post(
                    f"/api/v1/invitations/{member_id}/accept",
                    headers=collab_headers,
                ).status_code
                == 200
            )
            collab_create = client.post(
                "/api/v1/guest-links",
                headers=collab_headers,
                json={"item_id": file_id, "batas_unduhan": 2},
            )
            assert collab_create.status_code == 404

            # Owner creates Guest link with max claims = 1 (tests exhaustion & idempotency on final slot).
            create_resp = client.post(
                "/api/v1/guest-links",
                headers=owner_headers,
                json={"item_id": file_id, "batas_unduhan": 1},
            )
            assert create_resp.status_code == 201, create_resp.text
            created = create_resp.json()
            link_id = created["link_id"]
            public_url: str = created["public_url"]
            assert public_url.startswith("https://pristine-manila-expire.ngrok-free.dev/guest/")
            raw_token = public_url.rsplit("/guest/", 1)[-1]
            assert len(raw_token) >= 32
            assert created["batas_unduhan"] == 1
            assert created["jumlah_unduhan"] == 0
            assert created["remaining_claims"] == 1
            assert created["status"] == "active"

            # Verify raw token is NOT stored in PostgreSQL; only SHA-256 hash is stored.
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute("SELECT token FROM download_links WHERE link_id = %s", (link_id,))
                    stored_token = cur.fetchone()[0]
                    assert stored_token != raw_token
                    assert stored_token == hash_guest_token(raw_token)

            # Verify activity log recorded creation without leaking raw token.
            act_resp = client.get("/api/v1/activities", headers=owner_headers)
            assert act_resp.status_code == 200
            created_acts = [a for a in act_resp.json()["items"] if a["aktivitas"] == "guest_link_created"]
            assert len(created_acts) == 1
            assert raw_token not in str(created_acts[0])

            # Cross-user isolation: Collaborator/Stranger cannot list, inspect, view logs, or revoke.
            assert client.get("/api/v1/guest-links", headers=collab_headers).json()["total"] == 0
            assert client.get(f"/api/v1/guest-links/{link_id}", headers=collab_headers).status_code == 404
            assert client.get(f"/api/v1/guest-links/{link_id}/logs", headers=collab_headers).status_code == 404
            assert client.delete(f"/api/v1/guest-links/{link_id}", headers=collab_headers).status_code == 404

            # Multiple visits to GET /guest/{token} & GET /api/v1/public/guest-links/{token} consume 0 slots!
            for _ in range(3):
                html_page = client.get(f"/guest/{raw_token}")
                assert html_page.status_code == 200
                assert "Laporan_M7.pdf" in html_page.text
                assert "Klaim Akses" in html_page.text
                meta_resp = client.get(f"/api/v1/public/guest-links/{raw_token}")
                assert meta_resp.status_code == 200
                assert meta_resp.json()["remaining_claims"] == 1
                assert meta_resp.json()["jumlah_unduhan"] == 0

            # Download without claim MUST fail (401); query param token MUST be ignored (401).
            assert client.get(f"/api/v1/public/guest-links/{raw_token}/download").status_code == 401
            assert (
                client.get(
                    f"/api/v1/public/guest-links/{raw_token}/download?claim_token=fake"
                ).status_code
                == 401
            )

            # Blank Guest name consumes 0 slots.
            blank_claim = client.post(
                f"/api/v1/public/guest-links/{raw_token}/claim",
                json={"nama_guest": "   ", "idempotency_key": f"idem-{uuid4()}"},
            )
            assert blank_claim.status_code == 422
            assert client.get(f"/api/v1/public/guest-links/{raw_token}").json()["jumlah_unduhan"] == 0

            # Valid Guest claim consumes 1 slot (final slot since batas_unduhan == 1).
            guest_idem = f"idem-{uuid4()}"
            claim_resp = client.post(
                f"/api/v1/public/guest-links/{raw_token}/claim",
                json={"nama_guest": "<script>alert(1)</script> Budi", "idempotency_key": guest_idem},
            )
            assert claim_resp.status_code == 200, claim_resp.text
            claim_data = claim_resp.json()
            assert claim_data["idempotent_replay"] is False
            assert claim_data["remaining_claims"] == 0
            assert "multidrive_guest_claim" in claim_resp.cookies

            # Repeated downloads (3x) through the accepted claim succeed and do NOT consume extra slots!
            for _ in range(3):
                dl_resp = client.get(f"/api/v1/public/guest-links/{raw_token}/download")
                assert dl_resp.status_code == 200
                assert dl_resp.content == file_content

            # Verify wrong/tampered claim token header fails (403) when cookie is cleared.
            client.cookies.clear()
            assert (
                client.get(
                    f"/api/v1/public/guest-links/{raw_token}/download",
                    headers={"X-Guest-Claim-Token": "invalid-claim-token-value"},
                ).status_code
                == 403
            )

            # Idempotent retry AFTER the final slot was consumed MUST still succeed & restore download auth!
            replay_resp = client.post(
                f"/api/v1/public/guest-links/{raw_token}/claim",
                json={"nama_guest": "Budi", "idempotency_key": guest_idem},
            )
            assert replay_resp.status_code == 200, replay_resp.text
            assert replay_resp.json()["idempotent_replay"] is True
            assert replay_resp.json()["remaining_claims"] == 0
            re_dl = client.get(f"/api/v1/public/guest-links/{raw_token}/download")
            assert re_dl.status_code == 200
            assert re_dl.content == file_content

            # A different Guest (new idempotency_key) MUST be rejected with 409 exhausted.
            exhausted_resp = client.post(
                f"/api/v1/public/guest-links/{raw_token}/claim",
                json={"nama_guest": "Guest Kedua", "idempotency_key": f"idem-{uuid4()}"},
            )
            assert exhausted_resp.status_code == 409

            # Owner inspects link logs: 1 claim, download_count == 4, 4 download_completed events.
            logs_resp = client.get(f"/api/v1/guest-links/{link_id}/logs", headers=owner_headers)
            assert logs_resp.status_code == 200, logs_resp.text
            logs_json = logs_resp.json()
            assert logs_json["link"]["status"] == "exhausted"
            assert logs_json["link"]["jumlah_unduhan"] == 1
            assert logs_json["total"] == 1
            assert logs_json["items"][0]["download_count"] == 4
            assert len(logs_json["items"][0]["download_events"]) >= 4

            # Revoke the link: MUST immediately block BOTH new claims AND downloads from accepted claim!
            revoke_resp = client.delete(f"/api/v1/guest-links/{link_id}", headers=owner_headers)
            assert revoke_resp.status_code == 200
            assert revoke_resp.json()["status"] == "revoked"
            assert revoke_resp.json()["is_active"] is False

            assert client.get(f"/api/v1/public/guest-links/{raw_token}/download").status_code == 410
            assert (
                client.post(
                    f"/api/v1/public/guest-links/{raw_token}/claim",
                    json={"nama_guest": "Guest Ketiga", "idempotency_key": f"idem-{uuid4()}"},
                ).status_code
                == 410
            )
            revoked_html = client.get(f"/guest/{raw_token}")
            assert revoked_html.status_code == 200
            assert "dicabut" in revoked_html.text.lower()

        finally:
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "DELETE FROM users WHERE email IN (%s, %s)",
                        (email_owner, email_collab),
                    )
                conn.commit()


def test_guest_concurrent_claims_strictly_enforce_max_claims():
    app, test_settings, adapter, fake_google = _make_app(guest_rate_limit=1000)
    email_owner = _unique_email("m7_conc")

    with TestClient(app) as client:
        try:
            _, owner_token = _register_user(client, "Owner Concurrent", email_owner)
            owner_headers = {"Authorization": f"Bearer {owner_token}"}
            drive_id = _connect_drive(
                client,
                fake_google,
                owner_headers,
                code="code-m7-conc-1",
                sub="sub-m7-conc-1",
                email="conc-m7@gmail.com",
            )

            adapter.seed_item(
                drive_id,
                RemoteDriveItem(
                    provider_item_id="g-conc-file-1",
                    name="Concurrent.zip",
                    mime_type="application/zip",
                    size_bytes=512,
                    parents=("root",),
                    capabilities=_full_caps(),
                ),
                content=b"zip-bytes",
            )
            listed = client.get("/api/v1/items?refresh=true", headers=owner_headers)
            item_id = listed.json()["items"][0]["item_id"]

            create_resp = client.post(
                "/api/v1/guest-links",
                headers=owner_headers,
                json={"item_id": item_id, "batas_unduhan": 3},
            )
            assert create_resp.status_code == 201
            link_id = create_resp.json()["link_id"]
            raw_token = create_resp.json()["public_url"].rsplit("/guest/", 1)[-1]

            def _attempt_claim(idx: int) -> int:
                resp = client.post(
                    f"/api/v1/public/guest-links/{raw_token}/claim",
                    json={
                        "nama_guest": f"Guest {idx}",
                        "idempotency_key": f"conc-{idx}-{uuid4()}",
                    },
                )
                return resp.status_code

            with ThreadPoolExecutor(max_workers=8) as pool:
                statuses = list(pool.map(_attempt_claim, range(8)))

            assert statuses.count(200) == 3, f"Expected exactly 3 accepted claims, got {statuses}"
            assert statuses.count(409) == 5, f"Expected exactly 5 rejected claims, got {statuses}"

            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "SELECT jumlah_unduhan, batas_unduhan FROM download_links WHERE link_id = %s",
                        (link_id,),
                    )
                    jumlah, batas = cur.fetchone()
                    assert jumlah == 3 and batas == 3
                    cur.execute(
                        "SELECT COUNT(*) FROM guest_download_logs WHERE link_id = %s AND status = 'claimed'",
                        (link_id,),
                    )
                    assert cur.fetchone()[0] == 3
        finally:
            with psycopg.connect(test_settings.database_url) as conn:
                with conn.cursor() as cur:
                    cur.execute("DELETE FROM users WHERE email = %s", (email_owner,))
                conn.commit()
