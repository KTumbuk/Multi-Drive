"""Authentication endpoints: register, login, current session, and logout."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import psycopg
from fastapi import APIRouter, Depends, HTTPException, Request, status

from ..dependencies import AuthenticatedContext, enforce_rate_limit, get_current_auth, get_db_connection
from ..schemas import (
    AuthSessionResponse,
    CurrentUserResponse,
    LoginRequest,
    MessageResponse,
    RegisterRequest,
    SessionInfoResponse,
    UserProfileResponse,
)
from ..security import (
    generate_session_token,
    hash_password,
    normalize_email,
    verify_dummy_password,
    verify_password,
)

router = APIRouter(prefix="/api/v1/auth", tags=["Autentikasi"])


def _build_session_response(
    *,
    raw_token: str,
    expires_at: datetime,
    user_row: dict,
) -> AuthSessionResponse:
    return AuthSessionResponse(
        access_token=raw_token,
        token_type="bearer",
        expires_at=expires_at,
        user=UserProfileResponse(
            user_id=user_row["user_id"],
            nama=user_row["nama"],
            email=user_row["email"],
            created_at=user_row["created_at"],
        ),
    )


@router.post(
    "/register",
    response_model=AuthSessionResponse,
    status_code=status.HTTP_201_CREATED,
    dependencies=[Depends(enforce_rate_limit("register"))],
)
def register(
    payload: RegisterRequest,
    request: Request,
    conn: psycopg.Connection = Depends(get_db_connection),
) -> AuthSessionResponse:
    """Registers a new Multi Drive user into PostgreSQL `users` and starts a session.

    Does NOT create any Google Drive account automatically.
    """
    normalized_email = normalize_email(payload.email)
    password_hash = hash_password(payload.password)
    raw_token, token_hash = generate_session_token()

    ttl_hours = request.app.state.settings.session_ttl_hours
    now = datetime.now(timezone.utc)
    expires_at = now + timedelta(hours=ttl_hours)

    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO users (nama, email, password_hash)
                VALUES (%s, %s, %s)
                RETURNING user_id, nama, email, created_at
                """,
                (payload.nama, normalized_email, password_hash),
            )
            user_row = cur.fetchone()

            cur.execute(
                """
                INSERT INTO user_sessions (user_id, token_hash, expires_at, client_info)
                VALUES (%s, %s, %s, %s)
                """,
                (user_row["user_id"], token_hash, expires_at, payload.client_info),
            )
        conn.commit()
    except psycopg.errors.UniqueViolation:
        conn.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email ini sudah terdaftar. Silakan gunakan email lain atau masuk ke akun Anda.",
        ) from None

    return _build_session_response(
        raw_token=raw_token,
        expires_at=expires_at,
        user_row=user_row,
    )


@router.post(
    "/login",
    response_model=AuthSessionResponse,
    status_code=status.HTTP_200_OK,
    dependencies=[Depends(enforce_rate_limit("login"))],
)
def login(
    payload: LoginRequest,
    request: Request,
    conn: psycopg.Connection = Depends(get_db_connection),
) -> AuthSessionResponse:
    """Authenticates a registered Multi Drive user and issues a persistent session."""
    normalized_email = normalize_email(payload.email)
    invalid_credentials = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Email atau kata sandi salah.",
    )

    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT user_id, nama, email, password_hash, created_at
            FROM users
            WHERE email = %s
            """,
            (normalized_email,),
        )
        user_row = cur.fetchone()

    if user_row is None:
        verify_dummy_password(payload.password)
        raise invalid_credentials

    is_valid, needs_rehash = verify_password(payload.password, user_row["password_hash"])
    if not is_valid:
        raise invalid_credentials

    raw_token, token_hash = generate_session_token()
    ttl_hours = request.app.state.settings.session_ttl_hours
    now = datetime.now(timezone.utc)
    expires_at = now + timedelta(hours=ttl_hours)

    with conn.cursor() as cur:
        if needs_rehash:
            upgraded_hash = hash_password(payload.password)
            cur.execute(
                "UPDATE users SET password_hash = %s WHERE user_id = %s",
                (upgraded_hash, user_row["user_id"]),
            )
        cur.execute(
            """
            INSERT INTO user_sessions (user_id, token_hash, expires_at, client_info)
            VALUES (%s, %s, %s, %s)
            """,
            (user_row["user_id"], token_hash, expires_at, payload.client_info),
        )
    conn.commit()

    return _build_session_response(
        raw_token=raw_token,
        expires_at=expires_at,
        user_row=user_row,
    )


@router.get(
    "/me",
    response_model=CurrentUserResponse,
    status_code=status.HTTP_200_OK,
)
def get_me(
    auth: AuthenticatedContext = Depends(get_current_auth),
) -> CurrentUserResponse:
    """Validates the current session and returns the authenticated user's safe profile."""
    return CurrentUserResponse(
        user=UserProfileResponse(
            user_id=auth.user_id,
            nama=auth.nama,
            email=auth.email,
            created_at=auth.user_created_at,
        ),
        session=SessionInfoResponse(
            session_id=auth.session_id,
            created_at=auth.session_created_at,
            expires_at=auth.session_expires_at,
        ),
    )


@router.post(
    "/logout",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def logout(
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
) -> MessageResponse:
    """Revokes the active server-side session without affecting connected cloud drives."""
    now = datetime.now(timezone.utc)
    with conn.cursor() as cur:
        cur.execute(
            """
            UPDATE user_sessions
            SET revoked_at = %s
            WHERE session_id = %s AND revoked_at IS NULL
            """,
            (now, auth.session_id),
        )
    conn.commit()
    return MessageResponse(message="Berhasil keluar dari akun Multi Drive.")
