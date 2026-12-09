"""Pydantic v2 request and response schemas for Multi Drive backend."""

from __future__ import annotations

import re
from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

_EMAIL_REGEX = re.compile(r"^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$")


class RegisterRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    nama: str = Field(..., min_length=2, max_length=120)
    email: str = Field(..., min_length=5, max_length=254)
    password: str = Field(..., min_length=8, max_length=128)
    konfirmasi_password: str = Field(..., min_length=8, max_length=128)
    client_info: str | None = Field(default=None, max_length=255)

    @field_validator("nama")
    @classmethod
    def validate_nama(cls, value: str) -> str:
        cleaned = value.strip()
        if len(cleaned) < 2:
            raise ValueError("Nama lengkap minimal terdiri dari 2 karakter.")
        if len(cleaned) > 120:
            raise ValueError("Nama lengkap maksimal 120 karakter.")
        return cleaned

    @field_validator("email")
    @classmethod
    def validate_email(cls, value: str) -> str:
        cleaned = value.strip().lower()
        if len(cleaned) > 254 or not _EMAIL_REGEX.match(cleaned):
            raise ValueError("Format email tidak valid.")
        return cleaned

    @field_validator("password")
    @classmethod
    def validate_password(cls, value: str) -> str:
        if len(value) < 8:
            raise ValueError("Kata sandi minimal terdiri dari 8 karakter.")
        if not any(ch.isalpha() for ch in value) or not any(ch.isdigit() for ch in value):
            raise ValueError("Kata sandi harus mengandung minimal satu huruf dan satu angka.")
        return value

    @model_validator(mode="after")
    def validate_passwords_match(self) -> "RegisterRequest":
        if self.password != self.konfirmasi_password:
            raise ValueError("Konfirmasi kata sandi tidak cocok.")
        return self


class LoginRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    email: str = Field(..., min_length=3, max_length=254)
    password: str = Field(..., min_length=1, max_length=128)
    client_info: str | None = Field(default=None, max_length=255)

    @field_validator("email")
    @classmethod
    def validate_email(cls, value: str) -> str:
        cleaned = value.strip().lower()
        if len(cleaned) > 254 or not _EMAIL_REGEX.match(cleaned):
            raise ValueError("Format email tidak valid.")
        return cleaned


class UserProfileResponse(BaseModel):
    """Safe user profile exposed to clients. Never includes password_hash."""

    user_id: UUID
    nama: str
    email: str
    created_at: datetime


class SessionInfoResponse(BaseModel):
    session_id: UUID
    created_at: datetime
    expires_at: datetime


class AuthSessionResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    expires_at: datetime
    user: UserProfileResponse


class CurrentUserResponse(BaseModel):
    user: UserProfileResponse
    session: SessionInfoResponse


class MessageResponse(BaseModel):
    message: str


class DriveAccountResponse(BaseModel):
    """Safe connected-drive metadata returned to clients.

    Never exposes `credential_ref`, access tokens, refresh tokens, or secrets.
    """

    drive_id: UUID
    user_id: UUID
    provider: str
    account_email: str | None
    remote_account_id: str | None
    display_name: str | None = None
    kapasitas_total: int | None
    kapasitas_terpakai: int | None
    connected_at: datetime
    connection_status: str = "connected"
    last_verified_at: datetime | None = None
    last_error_message: str | None = None


class DriveQuotaResponse(BaseModel):
    """Explicit provider-reported storage quota response (never invented)."""

    drive_id: UUID
    account_email: str | None
    available: bool
    kapasitas_total: int | None
    kapasitas_terpakai: int | None
    kapasitas_tersedia: int | None
    updated_at: datetime


class GoogleOAuthConfigStatusResponse(BaseModel):
    provider: str = "google_drive"
    configured: bool
    message: str | None = None


class ProviderCapabilitiesResponse(BaseModel):
    provider: str
    display_name: str
    supports_listing: bool = True
    supports_upload: bool = True
    supports_download: bool = True
    supports_create_folder: bool = True
    supports_rename: bool = True
    supports_move: bool = True
    supports_delete_or_trash: bool = True
    supports_search: bool = True
    supports_quota: bool = True
    supports_shared_with_me: bool = False
    supports_workspace_export: bool = False
    delete_semantics: str = "trash"
    supported_account_types: list[str] = Field(default_factory=list)
    limitations: list[str] = Field(default_factory=list)


class CloudProviderStatusResponse(BaseModel):
    provider: str
    display_name: str
    configured: bool
    message: str | None = None
    capabilities: ProviderCapabilitiesResponse


class CloudProvidersListResponse(BaseModel):
    providers: list[CloudProviderStatusResponse]


class ProviderConnectStartRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    redirect_uri: str | None = Field(default=None, max_length=512)
    login_hint: str | None = Field(default=None, max_length=254)


class ProviderConnectStartResponse(BaseModel):
    provider: str
    authorization_url: str
    state: str
    expires_at: datetime
    mode: str


class ProviderCallbackCompleteRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    state: str = Field(..., min_length=16, max_length=256)
    code: str | None = Field(default=None, max_length=2048)
    error: str | None = Field(default=None, max_length=128)


class GoogleConnectStartRequest(BaseModel):
    """Initiates backend-managed Google OAuth for the authenticated Multi Drive user.

    Never accepts `user_id` — ownership is established strictly from the Bearer session.
    """

    model_config = ConfigDict(extra="forbid")

    redirect_uri: str | None = Field(default=None, max_length=512)
    login_hint: str | None = Field(default=None, max_length=254)


class GoogleReauthorizeStartRequest(BaseModel):
    """Initiates backend-managed Google OAuth reauthorization for an owned drive."""

    model_config = ConfigDict(extra="forbid")

    redirect_uri: str | None = Field(default=None, max_length=512)


class GoogleConnectStartResponse(BaseModel):
    authorization_url: str
    state: str
    expires_at: datetime
    mode: str


class GoogleCallbackCompleteRequest(BaseModel):
    """Submits the one-time OAuth callback result (code or error + state) to the backend."""

    model_config = ConfigDict(extra="forbid")

    state: str = Field(..., min_length=16, max_length=256)
    code: str | None = Field(default=None, max_length=2048)
    error: str | None = Field(default=None, max_length=128)


class DriveConnectCompleteResponse(BaseModel):
    account: DriveAccountResponse
    was_already_connected: bool
    mode: str
    message: str


# ---------------------------------------------------------------------------
# Milestone 4: Unified File Management & DRIVE_ITEMS Catalogue Schemas
# ---------------------------------------------------------------------------


class DriveItemCapabilitiesResponse(BaseModel):
    can_edit: bool = False
    can_rename: bool = False
    can_delete: bool = False
    can_trash: bool = False
    can_move_item_within_drive: bool = False
    can_add_children: bool = False
    can_download: bool = False


class DriveItemResponse(BaseModel):
    """Normalized cloud file/folder metadata scoped to its owning `drive_id`.

    Never exposes rclone remote names, tokens, or credentials.
    """

    item_id: UUID
    drive_id: UUID
    provider: str = "google_drive"
    account_email: str
    parent_item_id: UUID | None = None
    provider_item_id: str
    nama_item: str
    tipe_item: str
    mime_type: str
    ukuran_file: int | None = None
    is_private: bool = True
    created_at: datetime | None = None
    updated_at: datetime | None = None
    parents: list[str] = Field(default_factory=list)
    shared: bool = False
    owned_by_me: bool = True
    trashed: bool = False
    trashed_at: datetime | None = None
    web_view_link: str | None = None
    capabilities: DriveItemCapabilitiesResponse = Field(
        default_factory=DriveItemCapabilitiesResponse
    )
    owner_name: str | None = None
    owner_email: str | None = None
    collaborator_permissions: list[str] = Field(default_factory=list)
    is_shared_access: bool = False
    shared_root_item_id: UUID | None = None


class AccountOperationFailureResponse(BaseModel):
    drive_id: UUID
    account_email: str
    message: str
    requires_reauth: bool = False


class FileListResponse(BaseModel):
    items: list[DriveItemResponse]
    next_page_tokens: dict[str, str] = Field(default_factory=dict)
    account_failures: list[AccountOperationFailureResponse] = Field(default_factory=list)
    elapsed_ms: int = 0


class BreadcrumbItemResponse(BaseModel):
    item_id: UUID
    drive_id: UUID
    provider: str = "google_drive"
    account_email: str
    provider_item_id: str
    nama_item: str


class CreateFolderRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    drive_id: UUID | None = None
    name: str = Field(..., min_length=1, max_length=255)
    parent_item_id: UUID | None = None
    parent_provider_id: str | None = Field(default=None, max_length=512)


class RenameItemRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: str = Field(..., min_length=1, max_length=255)


class MoveItemRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    destination_parent_item_id: UUID | None = None
    destination_parent_provider_id: str | None = Field(default=None, max_length=512)


# ---------------------------------------------------------------------------
# Milestone 5: Sharing & Collaboration Schemas
# ---------------------------------------------------------------------------


class CreateShareRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    item_id: UUID
    recipient_email: str | None = Field(default=None, max_length=254)
    permissions: list[str] = Field(default_factory=lambda: ["view"])


class InviteMemberRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    email: str = Field(..., min_length=3, max_length=254)
    permissions: list[str] = Field(default_factory=lambda: ["view"])


class UpdateMemberPermissionRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    permissions: list[str] = Field(..., min_length=1)


class UpdateSharingStatusRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    is_private: bool


class ShareMemberResponse(BaseModel):
    member_id: UUID
    share_id: UUID
    user_id: UUID
    nama: str
    email: str
    permission: str
    permissions: list[str]
    invitation_status: str
    invited_at: datetime
    responded_at: datetime | None = None
    updated_at: datetime


class ShareSummaryResponse(BaseModel):
    share_id: UUID
    item_id: UUID
    nama_item: str
    tipe_item: str
    owner_id: UUID
    owner_name: str
    owner_email: str
    is_private: bool
    is_active: bool
    shared_at: datetime
    members: list[ShareMemberResponse] = Field(default_factory=list)


class ItemShareStatusResponse(BaseModel):
    item_id: UUID
    nama_item: str
    tipe_item: str
    is_private: bool
    active_share: ShareSummaryResponse | None = None


class ReceivedInvitationResponse(BaseModel):
    member_id: UUID
    share_id: UUID
    item_id: UUID
    nama_item: str
    tipe_item: str
    mime_type: str
    owner_id: UUID
    owner_name: str
    owner_email: str
    provider: str
    account_email: str
    permission: str
    permissions: list[str]
    invitation_status: str
    invited_at: datetime
    responded_at: datetime | None = None
    share_is_active: bool


class SharedWithMeItemResponse(BaseModel):
    item_id: UUID
    share_id: UUID
    member_id: UUID
    drive_id: UUID
    provider_item_id: str
    nama_item: str
    tipe_item: str
    mime_type: str
    ukuran_file: int | None = None
    owner_id: UUID
    owner_name: str
    owner_email: str
    provider: str
    account_email: str
    shared_at: datetime
    accepted_at: datetime | None = None
    permission: str
    permissions: list[str]
    capabilities: DriveItemCapabilitiesResponse = Field(
        default_factory=DriveItemCapabilitiesResponse
    )


# ---------------------------------------------------------------------------
# Milestone 6: Per-Drive Capacity Dashboard & Activity History Schemas
# ---------------------------------------------------------------------------


class DriveCapacityItemResponse(BaseModel):
    """Per-drive storage capacity snapshot (never fabricates unknown quotas as zero)."""

    drive_id: UUID
    provider: str
    provider_label: str
    account_email: str | None = None
    display_name: str | None = None
    connection_status: str = "connected"
    quota_status: str = "unavailable"  # fresh | stale | unavailable | error
    is_stale: bool = False
    kapasitas_total: int | None = None
    kapasitas_terpakai: int | None = None
    kapasitas_tersedia: int | None = None
    usage_percent: float | None = None
    quota_refreshed_at: datetime | None = None
    quota_error_message: str | None = None


class CapacityInformationalSummaryResponse(BaseModel):
    """Informational sum of separate known provider quotas (NOT physical storage pooling)."""

    total_drives: int
    drives_with_known_quota: int
    sum_known_total_bytes: int | None = None
    sum_known_used_bytes: int | None = None
    sum_known_available_bytes: int | None = None
    disclaimer: str


class CapacityDashboardResponse(BaseModel):
    drives: list[DriveCapacityItemResponse]
    summary: CapacityInformationalSummaryResponse
    stale_after_seconds: int = 900
    generated_at: datetime


class ActivityLogItemResponse(BaseModel):
    """Safe, permission-scoped activity history entry (never exposes secrets)."""

    activity_id: UUID
    aktivitas: str
    category: str
    description: str
    actor_user_id: UUID
    actor_name: str
    is_self_actor: bool
    item_id: UUID | None = None
    item_name: str | None = None
    item_type: str | None = None
    account_email: str | None = None
    activity_at: datetime
    safe_detail: str | None = None


class ActivityListResponse(BaseModel):
    items: list[ActivityLogItemResponse]
    total: int
    limit: int
    offset: int
    has_more: bool


# ---------------------------------------------------------------------------
# Milestone 7: Guest Download System Schemas
# ---------------------------------------------------------------------------


class CreateGuestLinkRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    item_id: UUID
    batas_unduhan: int = Field(ge=1, le=10000)


class GuestLinkSummaryResponse(BaseModel):
    link_id: UUID
    item_id: UUID
    nama_item: str
    tipe_item: str
    mime_type: str | None = None
    ukuran_file: int | None = None
    account_email: str | None = None
    batas_unduhan: int
    jumlah_unduhan: int
    remaining_claims: int
    is_active: bool
    status: Literal["active", "exhausted", "revoked", "file_unavailable"]
    created_at: datetime
    revoked_at: datetime | None = None
    total_download_events: int = 0


class CreateGuestLinkResponse(GuestLinkSummaryResponse):
    public_url: str


class GuestLinkListResponse(BaseModel):
    items: list[GuestLinkSummaryResponse]
    total: int


class GuestDownloadEventResponse(BaseModel):
    event_id: UUID
    event_status: str
    attempted_at: datetime
    detail: str | None = None


class GuestClaimLogItemResponse(BaseModel):
    log_id: UUID
    link_id: UUID
    nama_guest: str
    claimed_at: datetime
    status: str
    download_count: int
    last_downloaded_at: datetime | None = None
    failure_reason: str | None = None
    download_events: list[GuestDownloadEventResponse] = Field(default_factory=list)


class GuestClaimLogListResponse(BaseModel):
    link: GuestLinkSummaryResponse
    items: list[GuestClaimLogItemResponse]
    total: int
    limit: int
    offset: int
    has_more: bool


class PublicGuestLinkInfoResponse(BaseModel):
    link_status: Literal["available", "exhausted", "revoked", "file_unavailable"]
    can_claim: bool
    file_name: str | None = None
    mime_type: str | None = None
    file_size_bytes: int | None = None
    remaining_claims: int | None = None
    batas_unduhan: int | None = None
    jumlah_unduhan: int | None = None
    message: str


class GuestClaimRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    nama_guest: str = Field(min_length=1, max_length=120)
    idempotency_key: str = Field(min_length=8, max_length=128)

    @field_validator("nama_guest")
    @classmethod
    def validate_nama_guest(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("Nama Guest wajib diisi.")
        if any(ord(ch) < 32 for ch in cleaned):
            raise ValueError("Nama Guest mengandung karakter yang tidak valid.")
        return cleaned

    @field_validator("idempotency_key")
    @classmethod
    def validate_idempotency_key(cls, value: str) -> str:
        cleaned = value.strip()
        if len(cleaned) < 8:
            raise ValueError("Kunci idempotensi tidak valid.")
        if any(ord(ch) < 32 or ch.isspace() for ch in cleaned):
            raise ValueError("Kunci idempotensi mengandung karakter yang tidak valid.")
        return cleaned


class GuestClaimResponse(BaseModel):
    log_id: UUID
    nama_guest: str
    claimed_at: datetime
    idempotent_replay: bool
    remaining_claims: int
    download_url: str
    claim_token: str
    message: str
