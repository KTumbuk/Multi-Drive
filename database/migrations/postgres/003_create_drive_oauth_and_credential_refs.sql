-- Migration 003: Operational tables for backend-managed Google OAuth linking
-- and non-secret provider credential references (Milestone 3).
--
-- Does NOT alter or drop any of the 8 authoritative ERD tables (`users`,
-- `drive_accounts`, `drive_items`, `shares`, `share_members`, `download_links`,
-- `guest_download_logs`, `activity_logs`) or `user_sessions`.
--
-- Security guarantees:
-- - Plaintext OAuth access_token and refresh_token are NEVER stored in PostgreSQL.
-- - `drive_account_states.credential_ref` is an opaque non-secret identifier
--   pointing to an AES-256-GCM encrypted credential file on the Ubuntu server.
-- - `oauth_authorization_states.state_hash` stores only SHA-256(state), and
--   `code_verifier_encrypted` stores an AES-256-GCM encrypted PKCE verifier.

BEGIN;

CREATE TABLE IF NOT EXISTS drive_account_states (
    drive_id           UUID PRIMARY KEY REFERENCES drive_accounts(drive_id) ON DELETE CASCADE,
    credential_ref     VARCHAR(128) NOT NULL UNIQUE,
    display_name       VARCHAR(255),
    connection_status  VARCHAR(32) NOT NULL DEFAULT 'connected'
                       CHECK (connection_status IN ('connected', 'needs_auth', 'connection_failed')),
    last_verified_at   TIMESTAMPTZ,
    last_error_message TEXT,
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS oauth_authorization_states (
    state_id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    state_hash              CHAR(64) NOT NULL UNIQUE,
    user_id                 UUID NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    provider                VARCHAR(40) NOT NULL,
    mode                    VARCHAR(20) NOT NULL
                            CHECK (mode IN ('connect', 'reauthorize')),
    target_drive_id         UUID REFERENCES drive_accounts(drive_id) ON DELETE CASCADE,
    redirect_uri            TEXT NOT NULL,
    code_verifier_encrypted TEXT NOT NULL,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at              TIMESTAMPTZ NOT NULL,
    consumed_at             TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_oauth_auth_states_user_id
    ON oauth_authorization_states(user_id);

CREATE INDEX IF NOT EXISTS idx_oauth_auth_states_expires_at
    ON oauth_authorization_states(expires_at);

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'multidrive_app') THEN
        GRANT SELECT, INSERT, UPDATE, DELETE
            ON TABLE drive_account_states, oauth_authorization_states
            TO multidrive_app;
    END IF;
END
$$;

COMMIT;
