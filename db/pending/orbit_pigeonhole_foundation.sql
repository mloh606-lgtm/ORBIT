-- Unified In-tray only. Apply after legacy migration and routing protection. No new client grants or submission endpoints.
BEGIN;
ALTER TABLE orbit_tenant_internal.intray_requests ADD COLUMN attention_activity_id text, ADD COLUMN attention_recipient uuid REFERENCES auth.users(id), ADD COLUMN attention_reason text, ADD COLUMN attention_acknowledged_at timestamptz, ADD COLUMN attention_resolved_at timestamptz, ADD COLUMN attention_response text;
-- Separate attention reference avoids the existing Organised provenance guard.
-- Keep attention rows out of ordinary routing until dedicated guarded endpoints exist.
ALTER TABLE orbit_tenant_internal.intray_requests ADD CONSTRAINT scoped_intray_attention_fields CHECK ((attention_activity_id IS NULL AND attention_recipient IS NULL AND attention_reason IS NULL AND attention_acknowledged_at IS NULL AND attention_resolved_at IS NULL AND attention_response IS NULL) OR (attention_activity_id IS NOT NULL AND attention_recipient IS NOT NULL AND attention_reason IN ('decision','approval','assistance','risk','information')));
COMMIT;
-- DO NOT APPLY independently: unified routing and legacy compatibility endpoints must be guarded first.
