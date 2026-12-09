"""Protected connected-drive ownership and server-managed Google OAuth endpoints.

All endpoints enforce strict per-user isolation derived from the authenticated
Bearer session (or validated single-use OAuth state bound to `user_id`).
Provider tokens and credential references are NEVER returned in API responses.
"""

from __future__ import annotations

import html
from uuid import UUID

import psycopg
from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from fastapi.responses import HTMLResponse

from ..dependencies import AuthenticatedContext, get_current_auth, get_db_connection
from ..schemas import (
    CloudProvidersListResponse,
    DriveAccountResponse,
    DriveConnectCompleteResponse,
    GoogleCallbackCompleteRequest,
    GoogleConnectStartRequest,
    GoogleConnectStartResponse,
    GoogleOAuthConfigStatusResponse,
    GoogleReauthorizeStartRequest,
    MessageResponse,
    ProviderCallbackCompleteRequest,
    ProviderConnectStartRequest,
    ProviderConnectStartResponse,
)
from ..services.drive_oauth_service import DriveOAuthService

router = APIRouter(prefix="/api/v1/drives", tags=["Akun Drive"])


def _get_drive_service(request: Request) -> DriveOAuthService:
    return request.app.state.drive_oauth_service


def _render_callback_html(
    *,
    title: str,
    heading: str,
    message: str,
    is_success: bool,
) -> str:
    accent = "#1B5E20" if is_success else "#B71C1C"
    badge_bg = "#E8F5E9" if is_success else "#FFEBEE"
    badge_label = "Berhasil" if is_success else "Perhatian"
    esc_title = html.escape(title)
    esc_heading = html.escape(heading)
    esc_message = html.escape(message)
    return f"""<!DOCTYPE html>
<html lang="id">
<head>
  <meta charset="utf-8">
  <title>{esc_title}</title>
  <style>
    body {{
      margin: 0;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      background: #F4F6F9;
      font-family: "Segoe UI", system-ui, sans-serif;
      color: #1F2937;
    }}
    .card {{
      max-width: 480px;
      background: #FFFFFF;
      border-radius: 12px;
      padding: 28px 32px;
      box-shadow: 0 8px 24px rgba(15, 23, 42, 0.08);
      border: 1px solid #E5E7EB;
    }}
    .badge {{
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      background: {badge_bg};
      color: {accent};
      font-size: 12px;
      font-weight: 600;
      margin-bottom: 12px;
    }}
    h1 {{ font-size: 20px; margin: 0 0 10px 0; color: #111827; }}
    p {{ font-size: 14px; line-height: 1.6; margin: 0; color: #4B5563; }}
  </style>
</head>
<body>
  <main class="card">
    <div class="badge">{badge_label}</div>
    <h1>{esc_heading}</h1>
    <p>{esc_message}</p>
  </main>
</body>
</html>"""


@router.get(
    "/providers",
    response_model=CloudProvidersListResponse,
    status_code=status.HTTP_200_OK,
)
def list_supported_providers(
    auth: AuthenticatedContext = Depends(get_current_auth),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> CloudProvidersListResponse:
    """Lists supported cloud storage providers, OAuth configuration status, and capabilities."""
    del auth
    return service.list_providers_status()


@router.get(
    "/google/status",
    response_model=GoogleOAuthConfigStatusResponse,
    status_code=status.HTTP_200_OK,
)
def get_google_oauth_status(
    auth: AuthenticatedContext = Depends(get_current_auth),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> GoogleOAuthConfigStatusResponse:
    """Reports whether server-side Google OAuth is configured (no secrets exposed)."""
    del auth
    return service.get_google_config_status()


@router.post(
    "/google/connect",
    response_model=GoogleConnectStartResponse,
    status_code=status.HTTP_200_OK,
)
def start_google_connect(
    payload: GoogleConnectStartRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> GoogleConnectStartResponse:
    """Starts official Google OAuth account linking bound to the authenticated user."""
    return service.start_google_connect(
        conn,
        user_id=auth.user_id,
        redirect_uri=payload.redirect_uri,
        login_hint=payload.login_hint,
    )


@router.post(
    "/google/callback",
    response_model=DriveConnectCompleteResponse,
    status_code=status.HTTP_200_OK,
)
def complete_google_callback_authenticated(
    payload: GoogleCallbackCompleteRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> DriveConnectCompleteResponse:
    """Completes Google OAuth callback relayed by the authenticated desktop client.

    Verifies BOTH the Bearer session (`auth.user_id`) AND the single-use CSRF
    state bound to `auth.user_id`.
    """
    outcome = service.complete_google_callback(
        conn,
        state=payload.state,
        code=payload.code,
        error=payload.error,
        expected_user_id=auth.user_id,
    )
    if not outcome.success or outcome.response is None:
        raise HTTPException(
            status_code=outcome.status_code,
            detail=outcome.message,
        )
    return outcome.response


@router.get(
    "/google/callback",
    response_class=HTMLResponse,
)
def complete_google_callback_browser(
    state: str | None = Query(default=None),
    code: str | None = Query(default=None),
    error: str | None = Query(default=None),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> HTMLResponse:
    """Handles direct browser redirects from Google OAuth (e.g., public HTTPS deployment).

    User identity is established exclusively from the server-stored, single-use
    CSRF state record bound during `/google/connect` or `/{drive_id}/reauthorize`.
    """
    outcome = service.complete_google_callback(
        conn,
        state=state,
        code=code,
        error=error,
        expected_user_id=None,
    )
    body = _render_callback_html(
        title=outcome.title,
        heading=outcome.heading,
        message=(
            f"{outcome.message} Anda dapat menutup tab browser ini dan kembali ke aplikasi Multi Drive."
            if outcome.success
            else outcome.message
        ),
        is_success=outcome.success,
    )
    return HTMLResponse(
        content=body,
        status_code=outcome.status_code,
        headers={"Cache-Control": "no-store"},
    )


@router.get(
    "/{provider}/status",
    response_model=GoogleOAuthConfigStatusResponse,
    status_code=status.HTTP_200_OK,
)
def get_provider_oauth_status(
    provider: str,
    auth: AuthenticatedContext = Depends(get_current_auth),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> GoogleOAuthConfigStatusResponse:
    """Reports whether server-side OAuth is configured for a supported provider."""
    del auth
    return service.get_provider_config_status(provider)


@router.post(
    "/{provider}/connect",
    response_model=ProviderConnectStartResponse,
    status_code=status.HTTP_200_OK,
)
def start_provider_connect(
    provider: str,
    payload: ProviderConnectStartRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> ProviderConnectStartResponse:
    """Starts OAuth account linking for Google Drive, OneDrive, or Dropbox."""
    return service.start_provider_connect(
        conn,
        provider=provider,
        user_id=auth.user_id,
        redirect_uri=payload.redirect_uri,
        login_hint=payload.login_hint,
    )


@router.post(
    "/{provider}/callback",
    response_model=DriveConnectCompleteResponse,
    status_code=status.HTTP_200_OK,
)
def complete_provider_callback_authenticated(
    provider: str,
    payload: ProviderCallbackCompleteRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> DriveConnectCompleteResponse:
    """Completes an OAuth callback relayed by the authenticated desktop client for any provider."""
    outcome = service.complete_provider_callback(
        conn,
        provider=provider,
        state=payload.state,
        code=payload.code,
        error=payload.error,
        expected_user_id=auth.user_id,
    )
    if not outcome.success or outcome.response is None:
        raise HTTPException(
            status_code=outcome.status_code,
            detail=outcome.message,
        )
    return outcome.response


@router.get(
    "/{provider}/callback",
    response_class=HTMLResponse,
)
def complete_provider_callback_browser(
    provider: str,
    state: str | None = Query(default=None),
    code: str | None = Query(default=None),
    error: str | None = Query(default=None),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> HTMLResponse:
    """Handles direct browser redirects from Google, Microsoft, or Dropbox OAuth."""
    outcome = service.complete_provider_callback(
        conn,
        provider=provider,
        state=state,
        code=code,
        error=error,
        expected_user_id=None,
    )
    body = _render_callback_html(
        title=outcome.title,
        heading=outcome.heading,
        message=(
            f"{outcome.message} Anda dapat menutup tab browser ini dan kembali ke aplikasi Multi Drive."
            if outcome.success
            else outcome.message
        ),
        is_success=outcome.success,
    )
    return HTMLResponse(
        content=body,
        status_code=outcome.status_code,
        headers={"Cache-Control": "no-store"},
    )


@router.get(
    "",
    response_model=list[DriveAccountResponse],
    status_code=status.HTTP_200_OK,
)
def list_user_drives(
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> list[DriveAccountResponse]:
    """Lists connected cloud drive metadata strictly belonging to the authenticated user."""
    return service.list_user_drives(conn, user_id=auth.user_id)


@router.get(
    "/{drive_id}",
    response_model=DriveAccountResponse,
    status_code=status.HTTP_200_OK,
)
def get_user_drive(
    drive_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> DriveAccountResponse:
    """Returns metadata for a single connected drive owned by the authenticated user."""
    return service.get_user_drive(conn, user_id=auth.user_id, drive_id=drive_id)


@router.post(
    "/{drive_id}/verify",
    response_model=DriveAccountResponse,
    status_code=status.HTTP_200_OK,
)
def verify_user_drive(
    drive_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> DriveAccountResponse:
    """Verifies and refreshes an owned drive's server-side Google credentials."""
    return service.verify_user_drive(conn, user_id=auth.user_id, drive_id=drive_id)


@router.post(
    "/{drive_id}/reauthorize",
    response_model=GoogleConnectStartResponse,
    status_code=status.HTTP_200_OK,
)
def start_google_reauthorize(
    drive_id: UUID,
    payload: GoogleReauthorizeStartRequest,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> GoogleConnectStartResponse:
    """Starts Google OAuth reauthorization strictly for an owned connected drive."""
    return service.start_google_reauthorize(
        conn,
        user_id=auth.user_id,
        drive_id=drive_id,
        redirect_uri=payload.redirect_uri,
    )


@router.delete(
    "/{drive_id}",
    response_model=MessageResponse,
    status_code=status.HTTP_200_OK,
)
def disconnect_user_drive(
    drive_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: DriveOAuthService = Depends(_get_drive_service),
) -> MessageResponse:
    """Disconnects one owned connected drive without affecting other accounts or cloud files."""
    msg = service.disconnect_user_drive(conn, user_id=auth.user_id, drive_id=drive_id)
    return MessageResponse(message=msg)
