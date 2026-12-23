-- Retire unused experimental foundation; retain legacy access assignments.
BEGIN;
LOCK TABLE orbit_tenant_internal.assigned_authority IN ACCESS EXCLUSIVE MODE;
DO $$ BEGIN
IF EXISTS (SELECT 1 FROM pg_proc WHERE proname <> 'has_assigned_authority' AND prosrc ILIKE '%assigned_authority%' AND oid <> 0) THEN RAISE EXCEPTION 'Unexpected authority dependency'; END IF;
END $$;
DROP FUNCTION orbit_tenant_internal.has_assigned_authority(uuid,text) RESTRICT;
DROP TABLE orbit_tenant_internal.assigned_authority RESTRICT;
COMMIT;
