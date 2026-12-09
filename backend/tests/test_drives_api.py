"""Automated tests for Milestone 3: cloud account ownership, OAuth security,
encrypted credential storage, and strict cross-user isolation.
"""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import pytest
from fastapi.testclient import TestClient

from app.config import Settings, get_settings
from app.credentials.store import (
    CredentialStoreError,
    EncryptedFileCredentialStore,
    ProviderOAuthCredentials,
    SecretBox,
    build_credential_ref,
)
from app.main import create_app
from app.providers.google_oauth import (
    GoogleOAuthProvider,
    GoogleOAuthRevokedError,
    GoogleTokenBundle,
    GoogleVerifiedIdentity,
)
from app.security import hash_oauth_state


class FakeGoogleOAuthProvider(GoogleOAuthProvider):
    """Controllable Google OAuth provider for deterministic backend tests."""

    def __init__(self) -> None:
        self.configured = True
        self.public_cb: str | None = None
        self.code_map: dict[str, tuple[GoogleTokenBundle, GoogleVerifiedIdentity]] = {}
        self.token_identities: dict[str, GoogleVerifiedIdentity] = {}
        self.refresh_responses: dict[str, GoogleTokenBundle | Exception] = {}
        self.last_exchange: dict[str, str] | None = None

    @property
    def is_configured(self) -> bool:
        return self.configured

    @property
    def public_callback_uri(self) -> str | None:
        return self.public_cb

    def register_code(
        self,
        code: str,
        *,
        access_token: str,
        refresh_token: str | None,
        sub: str,
        email: str,
        display_name: str | None = None,
        kapasitas_total: int | None = 16106127360,
        kapasitas_terpakai: int | None = 1073741824,
        scopes: tuple[str, ...] | None = None,
        expires_in_seconds: int = 3600,
    ) -> None:
        bundle = GoogleTokenBundle(
            access_token=access_token,
            refresh_token=refresh_token,
            expires_at=datetime.now(timezone.utc) + timedelta(seconds=expires_in_seconds),
            token_type="Bearer",
            scopes=scopes if scopes is not None else self.REQUIRED_SCOPES,
        )
        identity = GoogleVerifiedIdentity(
            remote_account_id=sub,
            account_email=email,
            display_name=display_name,
            kapasitas_total=kapasitas_total,
            kapasitas_terpakai=kapasitas_terpakai,
        )
        self.code_map[code] = (bundle, identity)
        self.token_identities[access_token] = identity

    def build_authorization_url(
        self,
        *,
        redirect_uri: str,
        state: str,
        code_challenge: str,
        login_hint: str | None = None,
    ) -> str:
        hint = f"&login_hint={login_hint}" if login_hint else ""
        return (
            "https://accounts.google.com/o/oauth2/v2/auth"
            f"?client_id=test-client&redirect_uri={redirect_uri}"
            f"&state={state}&code_challenge={code_challenge}&code_challenge_method=S256"
            f"&access_type=offline&prompt=select_account+consent{hint}"
        )

    def exchange_authorization_code(
        self,
        *,
        code: str,
        redirect_uri: str,
        code_verifier: str,
    ) -> GoogleTokenBundle:
        self.last_exchange = {
            "code": code,
            "redirect_uri": redirect_uri,
            "code_verifier": code_verifier,
        }
        entry = self.code_map.get(code)
        if entry is None:
            raise GoogleOAuthRevokedError("Kode otorisasi tidak valid.", code="invalid_grant")
        return entry[0]

    def refresh_access_token(
        self,
        *,
        refresh_token: str,
        previous_scopes: tuple[str, ...] = (),
    ) -> GoogleTokenBundle:
        result = self.refresh_responses.get(refresh_token)
        if isinstance(result, Exception):
            raise result
        if isinstance(result, GoogleTokenBundle):
            return result
        raise GoogleOAuthRevokedError("Refresh token dicabut.", code="invalid_grant")

    def verify_account_identity_and_quota(
        self,
        *,
        access_token: str,
    ) -> GoogleVerifiedIdentity:
        identity = self.token_identities.get(access_token)
        if identity is None:
            raise GoogleOAuthRevokedError("Access token tidak valid.", code="userinfo_unauthorized")
        return identity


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


def _delete_users(client: TestClient, emails: list[str]) -> None:
    with client.app.state.db_pool.connection() as conn:
        with conn.cursor() as cur:
            for email in emails:
                cur.execute("DELETE FROM users WHERE email = %s", (email.lower(),))
        conn.commit()


def test_encrypted_file_credential_store_aead_and_no_plaintext(tmp_path: Path):
    box = SecretBox(os.urandom(32))
    store = EncryptedFileCredentialStore(store_dir=tmp_path / "creds", secret_box=box)

    drive_a = uuid.uuid4()
    drive_b = uuid.uuid4()
    ref_a = build_credential_ref("google_drive", drive_a)
    ref_b = build_credential_ref("google_drive", drive_b)

    creds = ProviderOAuthCredentials(
        provider="google_drive",
        remote_account_id="oidc-sub-secret-1",
        access_token="ya29.super-secret-access-token-12345",
        refresh_token="1//super-secret-refresh-token-67890",
        expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
        scopes=("openid", "email", "https://www.googleapis.com/auth/drive"),
    )
    store.save(ref_a, creds)

    # Raw encrypted file on disk must never contain plaintext tokens.
    enc_file = tmp_path / "creds" / f"{ref_a}.enc"
    assert enc_file.is_file()
    raw_disk = enc_file.read_text(encoding="ascii")
    assert "super-secret-access-token" not in raw_disk
    assert "super-secret-refresh-token" not in raw_disk
    assert "ya29." not in raw_disk

    # Decryption succeeds with matching credential_ref.
    loaded = store.load(ref_a)
    assert loaded is not None
    assert loaded.access_token == creds.access_token
    assert loaded.refresh_token == creds.refresh_token

    # Swapping encrypted ciphertext onto another credential_ref fails AEAD AAD check.
    swapped_file = tmp_path / "creds" / f"{ref_b}.enc"
    swapped_file.write_text(raw_disk, encoding="ascii")
    with pytest.raises(CredentialStoreError):
        store.load(ref_b)

    # Deleting ref_a leaves nothing behind.
    store.delete(ref_a)
    assert store.load(ref_a) is None


def test_multi_account_linking_isolation_duplicate_reauth_and_disconnect(tmp_path: Path):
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
    cred_store = EncryptedFileCredentialStore(store_dir=tmp_path / "creds", secret_box=box)
    fake_google = FakeGoogleOAuthProvider()

    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=cred_store,
        google_provider=fake_google,
    )

    email_a = _unique_email("usera")
    email_b = _unique_email("userb")

    with TestClient(app) as client:
        try:
            user_a_id, token_a = _register_user(client, "User A", email_a)
            user_b_id, token_b = _register_user(client, "User B", email_b)
            headers_a = {"Authorization": f"Bearer {token_a}"}
            headers_b = {"Authorization": f"Bearer {token_b}"}

            # 0. Reject untrusted extra user_id field and private LAN HTTP redirect URI.
            bad_extra = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"user_id": user_b_id, "redirect_uri": "http://127.0.0.1:45123/oauth2callback"},
            )
            assert bad_extra.status_code == 422

            bad_redirect = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"redirect_uri": "http://192.168.100.169:8000/api/v1/drives/google/callback"},
            )
            assert bad_redirect.status_code == 400

            # 1. User A connects Personal Google Drive.
            fake_google.register_code(
                "code-personal-1",
                access_token="at-personal-secret-1",
                refresh_token="rt-personal-secret-1",
                sub="google-oidc-sub-personal",
                email="personal.a@gmail.com",
                display_name="User A Personal",
                kapasitas_total=16106127360,
                kapasitas_terpakai=2147483648,
            )
            start_1 = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45123/oauth2callback"},
            )
            assert start_1.status_code == 200, start_1.text
            state_1 = start_1.json()["state"]
            assert "code_challenge=" in start_1.json()["authorization_url"]

            # Cross-user state theft attempt: User B submits User A's state -> REJECTED!
            theft = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_b,
                json={"state": state_1, "code": "code-personal-1"},
            )
            assert theft.status_code == 400

            # User A's state was NOT consumed by User B's failed attempt -> User A succeeds!
            done_1 = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": state_1, "code": "code-personal-1"},
            )
            assert done_1.status_code == 200, done_1.text
            body_1 = done_1.json()
            assert body_1["was_already_connected"] is False
            drive_a1 = body_1["account"]
            assert drive_a1["user_id"] == user_a_id
            assert drive_a1["remote_account_id"] == "google-oidc-sub-personal"
            assert drive_a1["account_email"] == "personal.a@gmail.com"
            assert drive_a1["kapasitas_total"] == 16106127360
            assert drive_a1["kapasitas_terpakai"] == 2147483648
            # Never expose tokens or credential_ref in API response!
            serialized_1 = done_1.text
            assert "at-personal-secret-1" not in serialized_1
            assert "rt-personal-secret-1" not in serialized_1
            assert "credential_ref" not in drive_a1

            # Replaying the same OAuth state MUST fail!
            replay = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": state_1, "code": "code-personal-1"},
            )
            assert replay.status_code == 400

            # Verify NO plaintext tokens exist anywhere in PostgreSQL!
            with client.app.state.db_pool.connection() as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "SELECT * FROM drive_accounts WHERE drive_id = %s",
                        (drive_a1["drive_id"],),
                    )
                    db_drive = cur.fetchone()
                    assert db_drive is not None
                    assert "at-personal-secret-1" not in str(db_drive)
                    assert "rt-personal-secret-1" not in str(db_drive)

                    cur.execute(
                        "SELECT * FROM drive_account_states WHERE drive_id = %s",
                        (drive_a1["drive_id"],),
                    )
                    db_state = cur.fetchone()
                    assert db_state is not None
                    ref_a1 = db_state["credential_ref"]
                    assert "at-personal-secret-1" not in str(db_state)
                    assert "rt-personal-secret-1" not in str(db_state)
            assert cred_store.exists(ref_a1)

            # 2. User A connects a SECOND independent Google account (University).
            fake_google.register_code(
                "code-uni-2",
                access_token="at-uni-secret-2",
                refresh_token="rt-uni-secret-2",
                sub="google-oidc-sub-uni",
                email="kampus.a@univ.ac.id",
                display_name="User A Kampus",
            )
            start_2 = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45124/oauth2callback"},
            )
            assert start_2.status_code == 200
            done_2 = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": start_2.json()["state"], "code": "code-uni-2"},
            )
            assert done_2.status_code == 200
            drive_a2 = done_2.json()["account"]
            assert drive_a2["drive_id"] != drive_a1["drive_id"]

            # 3. Duplicate connection (same OIDC sub, even with renamed alias email)
            # updates existing record without creating a duplicate!
            fake_google.register_code(
                "code-personal-dup",
                access_token="at-personal-secret-new",
                refresh_token=None,  # Google omits refresh_token on repeat consent -> must keep old one!
                sub="google-oidc-sub-personal",
                email="personal.a.alias@gmail.com",
                display_name="User A Personal",
            )
            start_dup = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45125/oauth2callback"},
            )
            done_dup = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": start_dup.json()["state"], "code": "code-personal-dup"},
            )
            assert done_dup.status_code == 200
            assert done_dup.json()["was_already_connected"] is True
            assert done_dup.json()["account"]["drive_id"] == drive_a1["drive_id"]
            assert done_dup.json()["account"]["account_email"] == "personal.a.alias@gmail.com"
            stored_after_dup = cred_store.load(ref_a1)
            assert stored_after_dup is not None
            assert stored_after_dup.access_token == "at-personal-secret-new"
            assert stored_after_dup.refresh_token == "rt-personal-secret-1"

            # 4. User B connects Work Google Drive (via GET HTML callback to test both paths!).
            fake_google.register_code(
                "code-work-b",
                access_token="at-work-b-secret",
                refresh_token="rt-work-b-secret",
                sub="google-oidc-sub-work-b",
                email="work.b@company.com",
                display_name="User B Work",
            )
            start_b = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_b,
                json={"redirect_uri": "http://127.0.0.1:45126/oauth2callback"},
            )
            assert start_b.status_code == 200
            cb_html = client.get(
                "/api/v1/drives/google/callback",
                params={"state": start_b.json()["state"], "code": "code-work-b"},
            )
            assert cb_html.status_code == 200
            assert "text/html" in cb_html.headers["content-type"]
            assert cb_html.headers.get("cache-control") == "no-store"

            # 5. STRICT ACCOUNT ISOLATION CHECKS!
            list_a = client.get("/api/v1/drives", headers=headers_a)
            list_b = client.get("/api/v1/drives", headers=headers_b)
            assert list_a.status_code == 200
            assert list_b.status_code == 200
            assert len(list_a.json()) == 2
            assert len(list_b.json()) == 1
            drive_b1 = list_b.json()[0]
            assert drive_b1["account_email"] == "work.b@company.com"
            assert all(d["user_id"] == user_a_id for d in list_a.json())
            assert all(d["user_id"] == user_b_id for d in list_b.json())

            # User A cannot read, verify, reauthorize, or disconnect User B's drive!
            assert client.get(f"/api/v1/drives/{drive_b1['drive_id']}", headers=headers_a).status_code == 404
            assert client.post(f"/api/v1/drives/{drive_b1['drive_id']}/verify", headers=headers_a).status_code == 404
            assert (
                client.post(
                    f"/api/v1/drives/{drive_b1['drive_id']}/reauthorize",
                    headers=headers_a,
                    json={"redirect_uri": "http://127.0.0.1:45127/oauth2callback"},
                ).status_code
                == 404
            )
            assert client.delete(f"/api/v1/drives/{drive_b1['drive_id']}", headers=headers_a).status_code == 404

            # User B's drive is still intact.
            assert client.get(f"/api/v1/drives/{drive_b1['drive_id']}", headers=headers_b).status_code == 200

            # 6. Reauthorization with WRONG Google account MUST reject (409) & preserve existing creds!
            start_reauth_bad = client.post(
                f"/api/v1/drives/{drive_a1['drive_id']}/reauthorize",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45128/oauth2callback"},
            )
            assert start_reauth_bad.status_code == 200
            assert "login_hint=personal.a.alias@gmail.com" in start_reauth_bad.json()["authorization_url"]

            mismatch_res = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": start_reauth_bad.json()["state"], "code": "code-uni-2"},
            )
            assert mismatch_res.status_code == 409
            # Existing valid credential MUST NOT be overwritten!
            preserved = cred_store.load(ref_a1)
            assert preserved is not None
            assert preserved.access_token == "at-personal-secret-new"

            # 7. Reauthorization with MATCHING Google account succeeds & updates credentials!
            fake_google.register_code(
                "code-personal-reauth-ok",
                access_token="at-personal-reauth-fresh",
                refresh_token="rt-personal-reauth-fresh",
                sub="google-oidc-sub-personal",
                email="personal.a@gmail.com",
                display_name="User A Personal",
            )
            start_reauth_ok = client.post(
                f"/api/v1/drives/{drive_a1['drive_id']}/reauthorize",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45129/oauth2callback"},
            )
            reauth_ok = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": start_reauth_ok.json()["state"], "code": "code-personal-reauth-ok"},
            )
            assert reauth_ok.status_code == 200
            assert reauth_ok.json()["mode"] == "reauthorize"
            updated_cred = cred_store.load(ref_a1)
            assert updated_cred is not None
            assert updated_cred.access_token == "at-personal-reauth-fresh"
            assert updated_cred.refresh_token == "rt-personal-reauth-fresh"

            # 8. Verify endpoint refreshes expired access token & isolates revoked token to one account.
            cred_store.save(
                ref_a1,
                ProviderOAuthCredentials(
                    provider="google_drive",
                    remote_account_id="google-oidc-sub-personal",
                    access_token="at-expired",
                    refresh_token="rt-personal-reauth-fresh",
                    expires_at=datetime.now(timezone.utc) - timedelta(minutes=5),
                    scopes=fake_google.REQUIRED_SCOPES,
                ),
            )
            fake_google.refresh_responses["rt-personal-reauth-fresh"] = GoogleTokenBundle(
                access_token="at-personal-refreshed",
                refresh_token=None,
                expires_at=datetime.now(timezone.utc) + timedelta(hours=1),
                token_type="Bearer",
                scopes=fake_google.REQUIRED_SCOPES,
            )
            fake_google.token_identities["at-personal-refreshed"] = GoogleVerifiedIdentity(
                remote_account_id="google-oidc-sub-personal",
                account_email="personal.a@gmail.com",
                display_name="User A Personal",
                kapasitas_total=16106127360,
                kapasitas_terpakai=3000000000,
            )
            verify_ok = client.post(
                f"/api/v1/drives/{drive_a1['drive_id']}/verify",
                headers=headers_a,
            )
            assert verify_ok.status_code == 200
            assert verify_ok.json()["connection_status"] == "connected"
            assert verify_ok.json()["kapasitas_terpakai"] == 3000000000

            # Revoke User A's second account -> only second account becomes needs_auth!
            fake_google.token_identities.pop("at-uni-secret-2", None)
            verify_revoked = client.post(
                f"/api/v1/drives/{drive_a2['drive_id']}/verify",
                headers=headers_a,
            )
            assert verify_revoked.status_code == 200
            assert verify_revoked.json()["connection_status"] == "needs_auth"
            assert (
                client.get(f"/api/v1/drives/{drive_a1['drive_id']}", headers=headers_a).json()[
                    "connection_status"
                ]
                == "connected"
            )

            # 9. Denied permission & expired state handled safely without altering accounts.
            start_denied = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45130/oauth2callback"},
            )
            denied_res = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": start_denied.json()["state"], "error": "access_denied"},
            )
            assert denied_res.status_code == 400

            start_expired = client.post(
                "/api/v1/drives/google/connect",
                headers=headers_a,
                json={"redirect_uri": "http://127.0.0.1:45131/oauth2callback"},
            )
            exp_state = start_expired.json()["state"]
            with client.app.state.db_pool.connection() as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        "UPDATE oauth_authorization_states SET expires_at = %s WHERE state_hash = %s",
                        (datetime.now(timezone.utc) - timedelta(minutes=1), hash_oauth_state(exp_state)),
                    )
                conn.commit()
            expired_res = client.post(
                "/api/v1/drives/google/callback",
                headers=headers_a,
                json={"state": exp_state, "code": "code-personal-1"},
            )
            assert expired_res.status_code == 400

            # 10. Disconnect Account 1 independently -> deletes ONLY Account 1 & its cred file!
            disc_res = client.delete(
                f"/api/v1/drives/{drive_a1['drive_id']}",
                headers=headers_a,
            )
            assert disc_res.status_code == 200
            assert not cred_store.exists(ref_a1)

            remaining_a = client.get("/api/v1/drives", headers=headers_a).json()
            assert len(remaining_a) == 1
            assert remaining_a[0]["drive_id"] == drive_a2["drive_id"]
            assert len(client.get("/api/v1/drives", headers=headers_b).json()) == 1
        finally:
            _delete_users(client, [email_a, email_b])
