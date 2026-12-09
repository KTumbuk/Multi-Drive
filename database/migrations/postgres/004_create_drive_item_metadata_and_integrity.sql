-- Migration 004: Operational metadata table & cross-drive parent integrity guard
-- for centralized file management (Milestone 4).
--
-- Does NOT alter or drop any column of the 8 authoritative ERD tables.
-- Stores metadata only (never file contents).

BEGIN;

CREATE TABLE IF NOT EXISTS drive_item_metadata (
    item_id            UUID PRIMARY KEY REFERENCES drive_items(item_id) ON DELETE CASCADE,
    mime_type          VARCHAR(255) NOT NULL DEFAULT 'application/octet-stream',
    provider_parent_id VARCHAR(512),
    is_shared_with_me  BOOLEAN NOT NULL DEFAULT FALSE,
    owned_by_me        BOOLEAN NOT NULL DEFAULT TRUE,
    can_rename         BOOLEAN NOT NULL DEFAULT FALSE,
    can_move           BOOLEAN NOT NULL DEFAULT FALSE,
    can_trash          BOOLEAN NOT NULL DEFAULT FALSE,
    can_download       BOOLEAN NOT NULL DEFAULT FALSE,
    can_add_children   BOOLEAN NOT NULL DEFAULT FALSE,
    web_view_link      TEXT,
    is_trashed         BOOLEAN NOT NULL DEFAULT FALSE,
    last_synced_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_drive_item_metadata_parent
    ON drive_item_metadata(provider_parent_id);

CREATE INDEX IF NOT EXISTS idx_drive_item_metadata_trashed
    ON drive_item_metadata(is_trashed);

CREATE INDEX IF NOT EXISTS idx_drive_items_drive_lower_nama
    ON drive_items(drive_id, LOWER(nama_item));

-- Enforce that parent_item_id never crosses drive_accounts and never references itself.
CREATE OR REPLACE FUNCTION enforce_drive_item_same_drive_parent()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    parent_drive_id UUID;
BEGIN
    IF NEW.parent_item_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF NEW.parent_item_id = NEW.item_id THEN
        RAISE EXCEPTION 'A drive_items row cannot be its own parent_item_id.';
    END IF;

    SELECT drive_id INTO parent_drive_id
    FROM drive_items
    WHERE item_id = NEW.parent_item_id;

    IF parent_drive_id IS NULL THEN
        RAISE EXCEPTION 'Parent drive_items row % does not exist.', NEW.parent_item_id;
    END IF;

    IF parent_drive_id <> NEW.drive_id THEN
        RAISE EXCEPTION 'parent_item_id (%) belongs to a different drive_id.', NEW.parent_item_id;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_drive_items_same_drive_parent ON drive_items;
CREATE TRIGGER trg_drive_items_same_drive_parent
    BEFORE INSERT OR UPDATE OF parent_item_id, drive_id
    ON drive_items
    FOR EACH ROW
    EXECUTE FUNCTION enforce_drive_item_same_drive_parent();

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'multidrive_app') THEN
        GRANT SELECT, INSERT, UPDATE, DELETE
            ON TABLE drive_item_metadata
            TO multidrive_app;
    END IF;
END
$$;

COMMIT;
