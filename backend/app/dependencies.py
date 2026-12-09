"""FastAPI dependencies for database connections, rate limiting, and auth."""

from __future__ import annotations

from collections.abc import Iterator
from dataclasses import dataclass
from datetime import datetime, timezone
from uuid import UUID

import psycopg
from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from .security import hash_session_token

_bearer_scheme = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class AuthenticatedContext:
    session_id: UUID
    session_created_at: datetime
    session_expires_at: datetime
    user_id: UUID
    nama: str
    email: str
    user_created_at: datetime


def get_db_connection(request: Request) -> Iterator[psycopg.Connection]:
    pool = request.app.state.db_pool
    with pool.connection() as conn:
        yield conn


def get_client_ip(request: Request) -> str:
    forwarded = request.headers.get("x-forwarded-for")
    if forwarded:
        return forwarded.split(",")[0].strip()
    if request.client and request.client.host:
        return request.client.host
    return "unknown"


def enforce_rate_limit(scope: str):
    """Creates a dependency enforcing per-IP sliding-window rate limits."""

    def _check(request: Request) -> None:
        settings = request.app.state.settings
        limiter = request.app.state.rate_limiter
        limit = (
            settings.login_rate_limit_per_min
            if scope == "login"
            else settings.register_rate_limit_per_min
        )
        client_ip = get_client_ip(request)
        allowed, retry_after = limiter.check(f"{scope}:{client_ip}", limit)
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=(
                    f"Terlalu banyak percobaan. Silakan coba lagi dalam {retry_after} detik."
                ),
                headers={"Retry-After": str(retry_after)},
            )

    return _check


def get_current_auth(
    credentials: HTTPAuthorizationCredentials | None = Depends(_bearer_scheme),
    conn: psycopg.Connection = Depends(get_db_connection),
) -> AuthenticatedContext:
    """Validates Bearer session token against PostgreSQL `user_sessions` and `users`."""
    unauthorized = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Sesi tidak valid atau telah berakhir. Silakan masuk kembali.",
        headers={"WWW-Authenticate": "Bearer"},
    )

    if (
        credentials is None
        or credentials.scheme.lower() != "bearer"
        or not credentials.credentials.strip()
    ):
        raise unauthorized

    token_hash = hash_session_token(credentials.credentials.strip())
    now = datetime.now(timezone.utc)

    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT
                s.session_id,
                s.created_at AS session_created_at,
                s.expires_at AS session_expires_at,
                s.revoked_at,
                u.user_id,
                u.nama,
                u.email,
                u.created_at AS user_created_at
            FROM user_sessions s
            JOIN users u ON u.user_id = s.user_id
            WHERE s.token_hash = %s
            """,
            (token_hash,),
        )
        row = cur.fetchone()

        if row is None:
            raise unauthorized

        if row["revoked_at"] is not None or row["session_expires_at"] <= now:
            raise unauthorized

        cur.execute(
            """
            UPDATE user_sessions
            SET last_used_at = %s
            WHERE session_id = %s
            """,
            (now, row["session_id"]),
        )
    conn.commit()

    return AuthenticatedContext(
        session_id=row["session_id"],
        session_created_at=row["session_created_at"],
        session_expires_at=row["session_expires_at"],
        user_id=row["user_id"],
        nama=row["nama"],
        email=row["email"],
        user_created_at=row["user_created_at"],
    )
