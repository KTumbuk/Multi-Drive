-- Migration 007: Additive schema updates for Milestone 7 (Guest Download System).
-- Preserves all existing ERD tables and data (`download_links`, `guest_download_logs`).

ALTER TABLE download_links
    ADD COLUMN IF NOT EXISTS revoked_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_download_links_owner_created
    ON download_links(owner_id, created_at DESC);

ALTER TABLE guest_download_logs
    ADD COLUMN IF NOT EXISTS idempotency_key VARCHAR(128);

ALTER TABLE guest_download_logs
    ADD COLUMN IF NOT EXISTS claim_token_hash CHAR(64);

ALTER TABLE guest_download_logs
    ADD COLUMN IF NOT EXISTS download_count INTEGER NOT NULL DEFAULT 0 CHECK (download_count >= 0);

ALTER TABLE guest_download_logs
    ADD COLUMN IF NOT EXISTS last_downloaded_at TIMESTAMPTZ;

ALTER TABLE guest_download_logs
    ADD COLUMN IF NOT EXISTS failure_reason TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_guest_logs_link_idempotency
    ON guest_download_logs(link_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL AND status = 'claimed';

CREATE UNIQUE INDEX IF NOT EXISTS uq_guest_logs_claim_token_hash
    ON guest_download_logs(claim_token_hash)
    WHERE claim_token_hash IS NOT NULL;

CREATE TABLE IF NOT EXISTS guest_download_events (
    event_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    log_id UUID NOT NULL REFERENCES guest_download_logs(log_id) ON DELETE CASCADE,
    link_id UUID NOT NULL REFERENCES download_links(link_id) ON DELETE CASCADE,
    event_status VARCHAR(32) NOT NULL CHECK (event_status IN ('download_started', 'download_completed', 'download_failed')),
    attempted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    detail TEXT
);

CREATE INDEX IF NOT EXISTS idx_guest_download_events_log_time
    ON guest_download_events(log_id, attempted_at DESC);

GRANT SELECT, INSERT, UPDATE, DELETE
    ON TABLE download_links, guest_download_logs, guest_download_events
    TO multidrive_app;
