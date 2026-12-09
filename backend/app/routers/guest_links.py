"""Owner management & public Guest web/API endpoints for Guest Download System."""

from __future__ import annotations

import html
import json
from urllib.parse import quote
from uuid import UUID

import psycopg
from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request, Response, status
from fastapi.responses import HTMLResponse, StreamingResponse

from ..dependencies import AuthenticatedContext, get_current_auth, get_db_connection
from ..schemas import (
    CreateGuestLinkRequest,
    CreateGuestLinkResponse,
    GuestClaimLogListResponse,
    GuestClaimRequest,
    GuestClaimResponse,
    GuestLinkListResponse,
    GuestLinkSummaryResponse,
    PublicGuestLinkInfoResponse,
)
from ..services.guest_link_service import GUEST_CLAIM_COOKIE_NAME, GuestLinkService

router = APIRouter(tags=["Tautan Guest"])


def _get_guest_service(request: Request) -> GuestLinkService:
    return request.app.state.guest_link_service


def _format_size(size_bytes: int | None) -> str:
    if size_bytes is None or size_bytes < 0:
        return "Ukuran tidak diketahui"
    if size_bytes < 1024:
        return f"{size_bytes} B"
    kb = size_bytes / 1024
    if kb < 1024:
        return f"{kb:.1f} KB"
    mb = kb / 1024
    if mb < 1024:
        return f"{mb:.1f} MB"
    gb = mb / 1024
    return f"{gb:.2f} GB"


def _render_guest_html(
    *,
    raw_token: str,
    info: PublicGuestLinkInfoResponse | None,
    error_message: str | None = None,
) -> str:
    safe_token_js = json.dumps(raw_token)
    safe_token_prefix_js = json.dumps(raw_token[:12])

    if error_message is not None or info is None:
        title = "Tautan Tidak Ditemukan"
        badge = "Tidak Valid"
        badge_bg = "#FEE2E2"
        badge_fg = "#991B1B"
        message = html.escape(error_message or "Tautan unduhan tidak ditemukan atau tidak valid.")
        body_html = f"""
        <div class="alert error">{message}</div>
        <p class="muted">Periksa kembali tautan yang Anda terima atau hubungi pemilik file.</p>
        """
    else:
        file_name = html.escape(info.file_name or "File Multi Drive")
        size_text = html.escape(_format_size(info.file_size_bytes))
        mime_text = html.escape(info.mime_type or "application/octet-stream")
        msg_text = html.escape(info.message)

        if info.link_status == "available":
            title = f"Unduh {file_name}"
            badge = f"Tersedia ({info.remaining_claims} klaim tersisa)"
            badge_bg = "#DCFCE7"
            badge_fg = "#166534"
            body_html = f"""
            <div class="file-box">
              <div class="file-name">{file_name}</div>
              <div class="file-meta">{size_text} &middot; {mime_text}</div>
            </div>
            <p class="lead">{msg_text}</p>
            <form id="claimForm" class="claim-form" autocomplete="off">
              <label for="namaGuest">Nama Lengkap / Identitas Anda</label>
              <input id="namaGuest" name="nama_guest" type="text" maxlength="120" required
                     placeholder="Contoh: Budi Santoso" />
              <button id="claimBtn" type="submit">Klaim Akses &amp; Siapkan Unduhan</button>
            </form>
            <div id="statusBox" class="alert hidden"></div>
            <div id="downloadSection" class="download-box hidden">
              <a id="downloadLink" class="download-btn" href="#">Unduh File Sekarang</a>
              <p class="muted">Mengunduh ulang dari klaim ini tidak mengurangi kuota klaim Anda.</p>
            </div>
            """
        elif info.link_status == "exhausted":
            title = f"Batas Klaim Habis - {file_name}"
            badge = "Batas Klaim Habis"
            badge_bg = "#FEF3C7"
            badge_fg = "#92400E"
            body_html = f"""
            <div class="file-box">
              <div class="file-name">{file_name}</div>
              <div class="file-meta">{size_text} &middot; {mime_text}</div>
            </div>
            <div class="alert warn">{msg_text}</div>
            <div id="retryClaimSection" class="hidden">
              <p class="muted">Jika Anda sudah pernah mengklaim tautan ini di peramban ini, Anda masih dapat mengunduh ulang file Anda.</p>
              <button id="recoverBtn" type="button" class="secondary-btn">Pulihkan Unduhan Saya</button>
            </div>
            <div id="statusBox" class="alert hidden"></div>
            <div id="downloadSection" class="download-box hidden">
              <a id="downloadLink" class="download-btn" href="#">Unduh File Sekarang</a>
              <p class="muted">Mengunduh ulang dari klaim ini tidak mengurangi kuota klaim Anda.</p>
            </div>
            """
        elif info.link_status == "revoked":
            title = f"Tautan Dicabut - {file_name}"
            badge = "Dicabut"
            badge_bg = "#FEE2E2"
            badge_fg = "#991B1B"
            body_html = f"""
            <div class="file-box">
              <div class="file-name">{file_name}</div>
              <div class="file-meta">{size_text} &middot; {mime_text}</div>
            </div>
            <div class="alert error">{msg_text}</div>
            """
        else:
            title = f"File Tidak Tersedia - {file_name}"
            badge = "Tidak Tersedia"
            badge_bg = "#E2E8F0"
            badge_fg = "#334155"
            body_html = f"""
            <div class="file-box">
              <div class="file-name">{file_name}</div>
            </div>
            <div class="alert warn">{msg_text}</div>
            """

    return f"""<!DOCTYPE html>
<html lang="id">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>{title} &mdash; Multi Drive</title>
  <style>
    :root {{
      color-scheme: light;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }}
    body {{
      margin: 0;
      min-height: 100vh;
      display: grid;
      place-items: center;
      background: #f1f5f9;
      color: #0f172a;
      padding: 20px;
    }}
    .card {{
      width: 100%;
      max-width: 480px;
      background: #ffffff;
      border: 1px solid #e2e8f0;
      border-radius: 16px;
      padding: 28px;
      box-shadow: 0 10px 30px rgba(15, 23, 42, 0.08);
      box-sizing: border-box;
    }}
    .header {{
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 12px;
      margin-bottom: 18px;
    }}
    .brand {{
      font-weight: 700;
      font-size: 16px;
      color: #1d4ed8;
    }}
    .badge {{
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 12px;
      font-weight: 600;
      background: {badge_bg};
      color: {badge_fg};
    }}
    .file-box {{
      background: #f8fafc;
      border: 1px solid #e2e8f0;
      border-radius: 12px;
      padding: 14px 16px;
      margin-bottom: 16px;
    }}
    .file-name {{
      font-weight: 700;
      font-size: 16px;
      word-break: break-word;
    }}
    .file-meta {{
      margin-top: 4px;
      font-size: 13px;
      color: #475569;
    }}
    .lead {{
      font-size: 14px;
      color: #334155;
      margin: 0 0 16px;
    }}
    label {{
      display: block;
      font-size: 13px;
      font-weight: 600;
      margin-bottom: 6px;
    }}
    input[type="text"] {{
      width: 100%;
      box-sizing: border-box;
      padding: 10px 12px;
      border: 1px solid #cbd5e1;
      border-radius: 10px;
      font-size: 14px;
      margin-bottom: 12px;
    }}
    button, .download-btn {{
      display: inline-block;
      width: 100%;
      box-sizing: border-box;
      text-align: center;
      text-decoration: none;
      padding: 11px 16px;
      border-radius: 10px;
      border: none;
      background: #1d4ed8;
      color: #ffffff;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
    }}
    button:disabled {{
      opacity: 0.65;
      cursor: not-allowed;
    }}
    .secondary-btn {{
      background: #0f172a;
      margin-top: 8px;
    }}
    .download-btn {{
      background: #15803d;
    }}
    .download-box {{
      margin-top: 16px;
    }}
    .alert {{
      margin-top: 14px;
      padding: 12px 14px;
      border-radius: 10px;
      font-size: 13px;
      line-height: 1.45;
    }}
    .alert.ok {{
      background: #dcfce7;
      color: #166534;
    }}
    .alert.warn {{
      background: #fef3c7;
      color: #92400e;
    }}
    .alert.error {{
      background: #fee2e2;
      color: #991b1b;
    }}
    .muted {{
      font-size: 12px;
      color: #64748b;
      margin-top: 10px;
      margin-bottom: 0;
    }}
    .hidden {{
      display: none;
    }}
  </style>
</head>
<body>
  <main class="card">
    <div class="header">
      <div class="brand">Multi Drive &middot; Unduhan Guest</div>
      <span class="badge">{html.escape(badge)}</span>
    </div>
    {body_html}
  </main>
  <script>
    (function () {{
      const token = {safe_token_js};
      const storageKey = "multidrive_guest_idem_" + {safe_token_prefix_js};
      const nameStorageKey = "multidrive_guest_name_" + {safe_token_prefix_js};

      function getOrCreateIdempotencyKey() {{
        try {{
          let existing = sessionStorage.getItem(storageKey);
          if (existing && existing.length >= 8) return existing;
          const generated = (window.crypto && crypto.randomUUID)
            ? crypto.randomUUID()
            : ("idem-" + Date.now() + "-" + Math.random().toString(16).slice(2));
          sessionStorage.setItem(storageKey, generated);
          return generated;
        }} catch (_) {{
          return "idem-" + Date.now() + "-" + Math.random().toString(16).slice(2);
        }}
      }}

      function showStatus(kind, text) {{
        const box = document.getElementById("statusBox");
        if (!box) return;
        box.className = "alert " + kind;
        box.textContent = text;
      }}

      function showDownload(downloadUrl) {{
        const sec = document.getElementById("downloadSection");
        const link = document.getElementById("downloadLink");
        if (sec && link) {{
          link.setAttribute("href", downloadUrl);
          sec.classList.remove("hidden");
        }}
      }}

      async function submitClaim(namaGuest, idemKey) {{
        const resp = await fetch("/api/v1/public/guest-links/" + encodeURIComponent(token) + "/claim", {{
          method: "POST",
          credentials: "same-origin",
          headers: {{ "Content-Type": "application/json" }},
          body: JSON.stringify({{ nama_guest: namaGuest, idempotency_key: idemKey }})
        }});
        const payload = await resp.json().catch(() => ({{}}));
        if (!resp.ok) {{
          throw new Error(payload.detail || "Gagal memproses klaim unduhan.");
        }}
        return payload;
      }}

      const form = document.getElementById("claimForm");
      if (form) {{
        const btn = document.getElementById("claimBtn");
        const input = document.getElementById("namaGuest");
        form.addEventListener("submit", async function (event) {{
          event.preventDefault();
          const nama = (input.value || "").trim();
          if (!nama) {{
            showStatus("error", "Nama Guest wajib diisi.");
            return;
          }}
          btn.disabled = true;
          try {{
            sessionStorage.setItem(nameStorageKey, nama);
          }} catch (_) {{}}
          const idemKey = getOrCreateIdempotencyKey();
          try {{
            const data = await submitClaim(nama, idemKey);
            showStatus("ok", data.message || "Klaim berhasil. File siap diunduh.");
            showDownload(data.download_url);
          }} catch (err) {{
            showStatus("error", err.message || "Gagal memproses klaim.");
            btn.disabled = false;
          }}
        }});
      }}

      const retrySection = document.getElementById("retryClaimSection");
      const recoverBtn = document.getElementById("recoverBtn");
      if (retrySection && recoverBtn) {{
        let existingKey = null;
        let existingName = "Guest";
        try {{
          existingKey = sessionStorage.getItem(storageKey);
          existingName = sessionStorage.getItem(nameStorageKey) || "Guest";
        }} catch (_) {{}}
        if (existingKey) {{
          retrySection.classList.remove("hidden");
          recoverBtn.addEventListener("click", async function () {{
            recoverBtn.disabled = true;
            try {{
              const data = await submitClaim(existingName, existingKey);
              showStatus("ok", data.message || "Klaim Anda dipulihkan.");
              showDownload(data.download_url);
            }} catch (err) {{
              showStatus("error", err.message || "Klaim tidak dapat dipulihkan.");
              recoverBtn.disabled = false;
            }}
          }});
        }}
      }}
    }})();
  </script>
</body>
</html>"""


# ---------------------------------------------------------------------------
# Owner Protected Endpoints
# ---------------------------------------------------------------------------


@router.post(
    "/api/v1/guest-links",
    response_model=CreateGuestLinkResponse,
    status_code=status.HTTP_201_CREATED,
)
def create_guest_link(
    payload: CreateGuestLinkRequest,
    request: Request,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> CreateGuestLinkResponse:
    """Creates a new Guest download link for an owned non-folder file."""
    fallback_base = str(request.base_url).rstrip("/")
    return service.create_guest_link(
        conn,
        owner_user_id=auth.user_id,
        item_id=payload.item_id,
        batas_unduhan=payload.batas_unduhan,
        fallback_base_url=fallback_base,
    )


@router.get(
    "/api/v1/guest-links",
    response_model=GuestLinkListResponse,
    status_code=status.HTTP_200_OK,
)
def list_guest_links(
    item_id: UUID | None = Query(default=None),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> GuestLinkListResponse:
    """Lists all Guest download links created by the authenticated Owner."""
    return service.list_owner_links(
        conn,
        owner_user_id=auth.user_id,
        item_id=item_id,
    )


@router.get(
    "/api/v1/guest-links/{link_id}",
    response_model=GuestLinkSummaryResponse,
    status_code=status.HTTP_200_OK,
)
def get_guest_link(
    link_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> GuestLinkSummaryResponse:
    """Returns details for a single Guest download link owned by the user."""
    return service.get_owner_link(
        conn,
        owner_user_id=auth.user_id,
        link_id=link_id,
    )


@router.get(
    "/api/v1/guest-links/{link_id}/logs",
    response_model=GuestClaimLogListResponse,
    status_code=status.HTTP_200_OK,
)
def list_guest_link_logs(
    link_id: UUID,
    limit: int = Query(default=25, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> GuestClaimLogListResponse:
    """Returns paginated Guest claim logs and download events for an owned link."""
    return service.list_link_logs(
        conn,
        owner_user_id=auth.user_id,
        link_id=link_id,
        limit=limit,
        offset=offset,
    )


@router.delete(
    "/api/v1/guest-links/{link_id}",
    response_model=GuestLinkSummaryResponse,
    status_code=status.HTTP_200_OK,
)
def revoke_guest_link(
    link_id: UUID,
    auth: AuthenticatedContext = Depends(get_current_auth),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> GuestLinkSummaryResponse:
    """Revokes an owned Guest download link immediately."""
    return service.revoke_guest_link(
        conn,
        owner_user_id=auth.user_id,
        link_id=link_id,
    )


# ---------------------------------------------------------------------------
# Public Guest Browser & API Endpoints (No Multi Drive account required)
# ---------------------------------------------------------------------------


@router.get("/guest/{token}", response_class=HTMLResponse)
def guest_landing_page(
    token: str,
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> HTMLResponse:
    """Public browser page for Guest claim & download. Never consumes a claim slot."""
    headers = {
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff",
    }
    try:
        info = service.inspect_public_link(conn, raw_token=token)
        body = _render_guest_html(raw_token=token, info=info)
        return HTMLResponse(content=body, status_code=status.HTTP_200_OK, headers=headers)
    except HTTPException as exc:
        body = _render_guest_html(
            raw_token=token,
            info=None,
            error_message=str(exc.detail),
        )
        return HTMLResponse(content=body, status_code=exc.status_code, headers=headers)


@router.get(
    "/api/v1/public/guest-links/{token}",
    response_model=PublicGuestLinkInfoResponse,
    status_code=status.HTTP_200_OK,
)
def inspect_public_guest_link(
    token: str,
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> PublicGuestLinkInfoResponse:
    """Public read-only link status metadata. Never consumes a claim slot."""
    return service.inspect_public_link(conn, raw_token=token)


@router.post(
    "/api/v1/public/guest-links/{token}/claim",
    response_model=GuestClaimResponse,
    status_code=status.HTTP_200_OK,
)
def claim_public_guest_link(
    token: str,
    payload: GuestClaimRequest,
    request: Request,
    response: Response,
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> GuestClaimResponse:
    """Validates and atomically accepts a Guest claim, setting an HttpOnly download cookie."""
    client_ip = request.client.host if request.client else "unknown"
    settings = request.app.state.settings
    rate_key = f"guest_claim:{client_ip}:{token[:8]}"
    allowed, retry_after = request.app.state.rate_limiter.check(
        rate_key, settings.guest_claim_rate_limit_per_min
    )
    if not allowed:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            headers={"Retry-After": str(retry_after)},
            detail="Terlalu banyak permintaan klaim. Silakan coba lagi sebentar lagi.",
        )

    claim_result, raw_claim_token = service.submit_guest_claim(
        conn,
        raw_token=token,
        nama_guest=payload.nama_guest,
        idempotency_key=payload.idempotency_key,
    )
    is_https = (
        request.url.scheme == "https"
        or request.headers.get("x-forwarded-proto", "").lower() == "https"
    )
    response.set_cookie(
        key=GUEST_CLAIM_COOKIE_NAME,
        value=raw_claim_token,
        httponly=True,
        samesite="lax",
        secure=is_https,
        path="/api/v1/public/guest-links",
        max_age=86400,
    )
    return claim_result


@router.get("/api/v1/public/guest-links/{token}/download")
def download_public_guest_file(
    token: str,
    request: Request,
    export_mime_type: str | None = Query(default=None),
    x_guest_claim_token: str | None = Header(default=None, alias="X-Guest-Claim-Token"),
    conn: psycopg.Connection = Depends(get_db_connection),
    service: GuestLinkService = Depends(_get_guest_service),
) -> StreamingResponse:
    """Streams the claimed file to the Guest using HttpOnly cookie or X-Guest-Claim-Token header."""
    raw_claim_token = request.cookies.get(GUEST_CLAIM_COOKIE_NAME) or x_guest_claim_token
    stream = service.prepare_guest_download(
        conn,
        raw_token=token,
        raw_claim_token=raw_claim_token,
        export_mime_type=export_mime_type,
    )
    encoded_name = quote(stream.filename, safe="")
    headers = {
        "Content-Disposition": f"attachment; filename*=UTF-8''{encoded_name}",
        "Cache-Control": "no-store",
    }
    if stream.content_length is not None:
        headers["Content-Length"] = str(stream.content_length)
    return StreamingResponse(
        stream.chunks,
        media_type=stream.content_type,
        headers=headers,
    )
