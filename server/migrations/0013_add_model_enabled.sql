-- Per-model publication switch: a disabled model stays configured (kept for
-- call history, aliases and edits) but is no longer offered to Cursor.
ALTER TABLE model_configs ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1));
