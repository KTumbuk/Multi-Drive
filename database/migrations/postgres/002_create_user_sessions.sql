-- Migration 002: Persistent server-side authentication sessions (approved for Milestone 2)
-- Does NOT modify any of the 8 existing ERD tables.
-- Stores only SHA-256 hashes of opaque bearer tokens so raw session secrets are never persisted.

BEGIN;

CREATE TABLE IF NOT EXISTS user_sessions (
    session_id   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id      UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    token_hash   CHAR(64) NOT NULL UNIQUE,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at   TIMESTAMPTZ NOT NULL,
    revoked_at   TIMESTAMPTZ,
    last_used_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    client_info  VARCHAR(255)
);

CREATE INDEX IF NOT EXISTS idx_user_sessions_user_id
    ON user_sessions(user_id);

CREATE INDEX IF NOT EXISTS idx_user_sessions_expires_at
    ON user_sessions(expires_at);

COMMIT;
