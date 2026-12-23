-- Add legacy metadata to canonical storage before compatibility cutover.
-- Additive only; no data movement, permission changes or legacy retirement.
BEGIN;
ALTER TABLE orbit_tenant_internal.intray_requests
 ADD COLUMN IF NOT EXISTS category text,
 ADD COLUMN IF NOT EXISTS assigned_slot smallint,
 ADD COLUMN IF NOT EXISTS organised_at timestamptz,
 ADD COLUMN IF NOT EXISTS retired_at timestamptz;
COMMIT;
