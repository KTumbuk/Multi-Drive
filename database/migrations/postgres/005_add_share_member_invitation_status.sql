-- Migration 005: Additive invitation lifecycle columns & indexes for Milestone 5
-- (Sharing & Collaboration).
--
-- Preserves all existing ERD tables and columns; strictly additive.

BEGIN;

ALTER TABLE share_members
    ADD COLUMN IF NOT EXISTS invitation_status VARCHAR(20) NOT NULL DEFAULT 'pending',
    ADD COLUMN IF NOT EXISTS responded_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conname = 'chk_share_members_invitation_status'
          AND conrelid = 'share_members'::regclass
    ) THEN
        ALTER TABLE share_members
            ADD CONSTRAINT chk_share_members_invitation_status
            CHECK (invitation_status IN ('pending', 'accepted', 'rejected', 'revoked'));
    END IF;
END
$$;

CREATE INDEX IF NOT EXISTS idx_share_members_user_status
    ON share_members(user_id, invitation_status);

CREATE INDEX IF NOT EXISTS idx_shares_owner_active
    ON shares(owner_id, is_active);

CREATE UNIQUE INDEX IF NOT EXISTS uq_shares_active_item
    ON shares(item_id)
    WHERE is_active = TRUE;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'multidrive_app') THEN
        GRANT SELECT, INSERT, UPDATE, DELETE
            ON TABLE shares, share_members
            TO multidrive_app;
    END IF;
END
$$;

COMMIT;
