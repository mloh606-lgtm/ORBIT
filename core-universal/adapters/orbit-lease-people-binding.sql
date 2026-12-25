ALTER TABLE orbit_tenant_internal.unified_edit_leases ADD COLUMN IF NOT EXISTS holder_people_id uuid;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_lease_people_identity() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $f$
BEGIN
SELECT i.people_id INTO STRICT NEW.holder_people_id FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=NEW.holder_uid AND (NEW.subsidiary_id IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=NEW.subsidiary_id AND m.email=i.email AND m.member_slot=NEW.holder_slot AND m.active));
IF NEW.holder_people_id IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
RETURN NEW;
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.bind_lease_people_identity() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS bind_lease_people_identity ON orbit_tenant_internal.unified_edit_leases;
CREATE TRIGGER bind_lease_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.unified_edit_leases FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_lease_people_identity();
UPDATE orbit_tenant_internal.unified_edit_leases SET holder_uid=holder_uid;
ALTER TABLE orbit_tenant_internal.unified_edit_leases ALTER COLUMN holder_people_id SET NOT NULL;
