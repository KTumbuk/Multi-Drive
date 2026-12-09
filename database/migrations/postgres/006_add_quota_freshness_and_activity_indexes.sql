-- Migration 006: Additive quota freshness columns on `drive_account_states`
-- and query indexes on `activity_logs` (Milestone 6).
--
-- Does NOT alter or drop any column of the 8 authoritative ERD tables.

BEGIN;

ALTER TABLE drive_account_states
    ADD COLUMN IF NOT EXISTS quota_refreshed_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS quota_status VARCHAR(32) NOT NULL DEFAULT 'unavailable',
    ADD COLUMN IF NOT EXISTS quota_error_message TEXT;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conname = 'chk_drive_account_states_quota_status'
          AND conrelid = 'drive_account_states'::regclass
    ) THEN
        ALTER TABLE drive_account_states
            ADD CONSTRAINT chk_drive_account_states_quota_status
            CHECK (quota_status IN ('fresh', 'stale', 'unavailable', 'error'));
    END IF;
END
$$;

-- Backfill existing drives that already have cached quota values as 'stale'
-- until a fresh provider quota check completes.
UPDATE drive_account_states s
SET quota_refreshed_at = COALESCE(s.quota_refreshed_at, s.last_verified_at, s.updated_at),
    quota_status = 'stale'
FROM drive_accounts d
WHERE d.drive_id = s.drive_id
  AND (d.kapasitas_total IS NOT NULL OR d.kapasitas_terpakai IS NOT NULL)
  AND s.quota_status = 'unavailable';

CREATE INDEX IF NOT EXISTS idx_activity_logs_time_desc
    ON activity_logs(activity_at DESC);

CREATE INDEX IF NOT EXISTS idx_activity_logs_aktivitas_time
    ON activity_logs(aktivitas, activity_at DESC);

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'multidrive_app') THEN
        GRANT SELECT, INSERT, UPDATE, DELETE
            ON TABLE drive_account_states, activity_logs
            TO multidrive_app;
    END IF;
END
$$;

COMMIT;
