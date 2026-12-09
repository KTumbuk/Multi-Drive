-- Migration 001: Authoritative Multi Drive ERD schema (PostgreSQL)
-- Matches ERD.docx and Database.md (already applied on Ubuntu PostgreSQL).

BEGIN;

CREATE TABLE IF NOT EXISTS users (
    user_id       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    nama          VARCHAR(120) NOT NULL,
    email         VARCHAR(254) NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS drive_accounts (
    drive_id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id            UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    provider           VARCHAR(40) NOT NULL,
    account_email      VARCHAR(254),
    remote_account_id  VARCHAR(255),
    kapasitas_total    BIGINT,
    kapasitas_terpakai BIGINT,
    connected_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_drive_accounts_user_provider_remote
        UNIQUE (user_id, provider, remote_account_id)
);

CREATE INDEX IF NOT EXISTS idx_drive_accounts_user_id
    ON drive_accounts(user_id);

CREATE TABLE IF NOT EXISTS drive_items (
    item_id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    drive_id         UUID NOT NULL REFERENCES drive_accounts(drive_id) ON DELETE CASCADE,
    parent_item_id   UUID REFERENCES drive_items(item_id) ON DELETE CASCADE,
    provider_item_id VARCHAR(512) NOT NULL,
    nama_item        TEXT NOT NULL,
    tipe_item        VARCHAR(30) NOT NULL,
    ukuran_file      BIGINT,
    is_private       BOOLEAN NOT NULL DEFAULT TRUE,
    created_at       TIMESTAMPTZ DEFAULT NOW(),
    updated_at       TIMESTAMPTZ DEFAULT NOW(),
    CONSTRAINT uq_drive_items_drive_provider_item
        UNIQUE (drive_id, provider_item_id)
);

CREATE INDEX IF NOT EXISTS idx_drive_items_drive_nama
    ON drive_items(drive_id, nama_item);

CREATE INDEX IF NOT EXISTS idx_drive_items_parent_item_id
    ON drive_items(parent_item_id);

CREATE TABLE IF NOT EXISTS shares (
    share_id  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    item_id   UUID NOT NULL REFERENCES drive_items(item_id) ON DELETE CASCADE,
    owner_id  UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    shared_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    is_active BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE INDEX IF NOT EXISTS idx_shares_item_active
    ON shares(item_id, is_active);

CREATE TABLE IF NOT EXISTS share_members (
    member_id  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    share_id   UUID NOT NULL REFERENCES shares(share_id) ON DELETE CASCADE,
    user_id    UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    permission VARCHAR(100) NOT NULL,
    invited_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_share_members_share_user
        UNIQUE (share_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_share_members_user_share
    ON share_members(user_id, share_id);

CREATE TABLE IF NOT EXISTS download_links (
    link_id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    item_id        UUID NOT NULL REFERENCES drive_items(item_id) ON DELETE CASCADE,
    owner_id       UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    token          TEXT NOT NULL UNIQUE,
    batas_unduhan  INTEGER NOT NULL CHECK (batas_unduhan > 0),
    jumlah_unduhan INTEGER NOT NULL DEFAULT 0 CHECK (jumlah_unduhan >= 0),
    is_active      BOOLEAN NOT NULL DEFAULT TRUE,
    expires_at     TIMESTAMPTZ,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_download_links_item_id
    ON download_links(item_id);

CREATE TABLE IF NOT EXISTS guest_download_logs (
    log_id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    link_id       UUID NOT NULL REFERENCES download_links(link_id) ON DELETE CASCADE,
    nama_guest    VARCHAR(200) NOT NULL,
    downloaded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status        VARCHAR(40) NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_guest_download_logs_link_time
    ON guest_download_logs(link_id, downloaded_at);

CREATE TABLE IF NOT EXISTS activity_logs (
    activity_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    item_id     UUID REFERENCES drive_items(item_id) ON DELETE SET NULL,
    aktivitas   VARCHAR(120) NOT NULL,
    activity_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    detail      TEXT
);

CREATE INDEX IF NOT EXISTS idx_activity_logs_user_time
    ON activity_logs(user_id, activity_at);

CREATE INDEX IF NOT EXISTS idx_activity_logs_item_time
    ON activity_logs(item_id, activity_at);

COMMIT;
