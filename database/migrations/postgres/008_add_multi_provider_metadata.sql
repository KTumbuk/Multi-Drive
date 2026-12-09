-- Migration 008: Additive multi-provider metadata for OneDrive & Dropbox (Milestone 8).
-- Preserves all existing ERD tables, columns, and Google Drive records.

ALTER TABLE drive_account_states
    ADD COLUMN IF NOT EXISTS provider_metadata_json TEXT;

ALTER TABLE drive_item_metadata
    ADD COLUMN IF NOT EXISTS provider_path TEXT;

CREATE INDEX IF NOT EXISTS idx_drive_item_metadata_provider_path
    ON drive_item_metadata(provider_path)
    WHERE provider_path IS NOT NULL;

GRANT SELECT, INSERT, UPDATE, DELETE
    ON TABLE drive_accounts, drive_account_states, drive_items, drive_item_metadata
    TO multidrive_app;
