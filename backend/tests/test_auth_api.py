"""Automated end-to-end API tests for Multi Drive Milestone 2 authentication."""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

from app.config import Settings, get_settings
from app.credentials.store import InMemoryCredentialStore, SecretBox
from app.main import create_app
from app.security import hash_session_token


@pytest.fixture()
def client():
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
    app = create_app(
        test_settings,
        secret_box=box,
        credential_store=InMemoryCredentialStore(box),
    )
    with TestClient(app) as test_client:
        yield test_client


def _unique_email(prefix: str = "testuser") -> str:
    return f"{prefix}.{uuid.uuid4().hex[:10]}@example.com"


def _delete_user_by_email(client: TestClient, email: str) -> None:
    with client.app.state.db_pool.connection() as conn:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM users WHERE email = %s", (email.strip().lower(),))
        conn.commit()


def test_health_endpoint(client: TestClient):
    res = client.get("/api/v1/health")
    assert res.status_code == 200
    assert res.json() == {"status": "ok", "database": "connected"}


def test_register_login_session_logout_lifecycle(client: TestClient):
    email = _unique_email("lifecycle")
    try:
        # 1. Register new user
        reg_res = client.post(
            "/api/v1/auth/register",
            json={
                "nama": "Budi Santoso",
                "email": f"  {email.upper()}  ",
                "password": "Password123",
                "konfirmasi_password": "Password123",
                "client_info": "pytest-windows",
            },
        )
        assert reg_res.status_code == 201, reg_res.text
        reg_body = reg_res.json()
        assert reg_body["user"]["nama"] == "Budi Santoso"
        assert reg_body["user"]["email"] == email
        assert "password_hash" not in reg_body["user"]
        assert "password" not in reg_body
        reg_token = reg_body["access_token"]
        assert len(reg_token) >= 32

        # Verify DB stores Argon2 hash (not plaintext) and no automatic drive_accounts created
        with client.app.state.db_pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT password_hash FROM users WHERE email = %s",
                    (email,),
                )
                row = cur.fetchone()
                assert row is not None
                assert row["password_hash"].startswith("$argon2id$")
                assert "Password123" not in row["password_hash"]

                cur.execute(
                    "SELECT COUNT(*) AS cnt FROM drive_accounts WHERE user_id = %s",
                    (reg_body["user"]["user_id"],),
                )
                assert cur.fetchone()["cnt"] == 0

        # 2. Duplicate email rejected with 409
        dup_res = client.post(
            "/api/v1/auth/register",
            json={
                "nama": "Duplikat",
                "email": email,
                "password": "Password123",
                "konfirmasi_password": "Password123",
            },
        )
        assert dup_res.status_code == 409

        # 3. Validate session with /me
        me_res = client.get(
            "/api/v1/auth/me",
            headers={"Authorization": f"Bearer {reg_token}"},
        )
        assert me_res.status_code == 200
        assert me_res.json()["user"]["email"] == email
        assert "password_hash" not in me_res.json()["user"]

        # 4. Login with wrong password rejected with safe message
        bad_pw_res = client.post(
            "/api/v1/auth/login",
            json={"email": email, "password": "WrongPassword99"},
        )
        assert bad_pw_res.status_code == 401
        bad_pw_detail = bad_pw_res.json()["detail"]

        # 5. Unknown email receives identical safe message (no user enumeration)
        unknown_res = client.post(
            "/api/v1/auth/login",
            json={"email": _unique_email("unknown"), "password": "WrongPassword99"},
        )
        assert unknown_res.status_code == 401
        assert unknown_res.json()["detail"] == bad_pw_detail

        # 6. Login with valid credentials succeeds
        login_res = client.post(
            "/api/v1/auth/login",
            json={"email": email.upper(), "password": "Password123"},
        )
        assert login_res.status_code == 200
        login_token = login_res.json()["access_token"]
        assert login_token != reg_token

        # 7. Protected drives endpoint works and returns empty list for new user
        drives_res = client.get(
            "/api/v1/drives",
            headers={"Authorization": f"Bearer {login_token}"},
        )
        assert drives_res.status_code == 200
        assert drives_res.json() == []

        # 8. Logout invalidates session server-side
        logout_res = client.post(
            "/api/v1/auth/logout",
            headers={"Authorization": f"Bearer {login_token}"},
        )
        assert logout_res.status_code == 200

        after_logout = client.get(
            "/api/v1/auth/me",
            headers={"Authorization": f"Bearer {login_token}"},
        )
        assert after_logout.status_code == 401
    finally:
        _delete_user_by_email(client, email)


def test_expired_session_and_unauthenticated_rejected(client: TestClient):
    # Unauthenticated request to protected endpoints fails with 401
    assert client.get("/api/v1/auth/me").status_code == 401
    assert client.get("/api/v1/drives").status_code == 401
    assert client.post("/api/v1/auth/logout").status_code == 401
    assert client.post("/api/v1/drives/google/connect", json={}).status_code == 401

    email = _unique_email("expired")
    try:
        reg_res = client.post(
            "/api/v1/auth/register",
            json={
                "nama": "Siti Rahma",
                "email": email,
                "password": "Password123",
                "konfirmasi_password": "Password123",
            },
        )
        assert reg_res.status_code == 201
        token = reg_res.json()["access_token"]

        # Force-expire the session in PostgreSQL
        with client.app.state.db_pool.connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "UPDATE user_sessions SET expires_at = %s WHERE token_hash = %s",
                    (datetime.now(timezone.utc) - timedelta(minutes=5), hash_session_token(token)),
                )
            conn.commit()

        me_res = client.get(
            "/api/v1/auth/me",
            headers={"Authorization": f"Bearer {token}"},
        )
        assert me_res.status_code == 401
    finally:
        _delete_user_by_email(client, email)


def test_invalid_registration_inputs_rejected(client: TestClient):
    # Mismatched passwords
    res1 = client.post(
        "/api/v1/auth/register",
        json={
            "nama": "Tester",
            "email": _unique_email("mismatch"),
            "password": "Password123",
            "konfirmasi_password": "Password999",
        },
    )
    assert res1.status_code == 422

    # Invalid email
    res2 = client.post(
        "/api/v1/auth/register",
        json={
            "nama": "Tester",
            "email": "bukan-email",
            "password": "Password123",
            "konfirmasi_password": "Password123",
        },
    )
    assert res2.status_code == 422

    # Weak password (no digits)
    res3 = client.post(
        "/api/v1/auth/register",
        json={
            "nama": "Tester",
            "email": _unique_email("weak"),
            "password": "PasswordOnly",
            "konfirmasi_password": "PasswordOnly",
        },
    )
    assert res3.status_code == 422


def test_login_rate_limiting():
    base = get_settings()
    strict_settings = Settings(
        database_url=base.database_url,
        app_host=base.app_host,
        app_port=base.app_port,
        session_ttl_hours=base.session_ttl_hours,
        login_rate_limit_per_min=2,
        register_rate_limit_per_min=2,
    )
    box = SecretBox(os.urandom(32))
    app = create_app(
        strict_settings,
        secret_box=box,
        credential_store=InMemoryCredentialStore(box),
    )
    with TestClient(app) as limited_client:
        r1 = limited_client.post(
            "/api/v1/auth/login",
            json={"email": "nobody@example.com", "password": "Password123"},
        )
        r2 = limited_client.post(
            "/api/v1/auth/login",
            json={"email": "nobody@example.com", "password": "Password123"},
        )
        r3 = limited_client.post(
            "/api/v1/auth/login",
            json={"email": "nobody@example.com", "password": "Password123"},
        )
        assert r1.status_code == 401
        assert r2.status_code == 401
        assert r3.status_code == 429
