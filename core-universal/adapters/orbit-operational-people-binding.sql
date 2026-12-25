ALTER TABLE orbit_activity_internal.events ALTER COLUMN actor_people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.document_uploads ADD COLUMN uploader_people_id uuid;
ALTER TABLE orbit_tenant_internal.intray_requests ADD COLUMN assigned_people_id uuid;
ALTER TABLE orbit_private.orbit_intray_retired_storage ADD COLUMN assigned_people_id uuid;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_operational_people_identity() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE pid uuid; sid uuid; sl smallint;
BEGIN
IF TG_TABLE_NAME='document_uploads' THEN
 IF TG_OP='UPDATE' THEN IF NEW.subsidiary_id=OLD.subsidiary_id AND NEW.uploader=OLD.uploader AND NEW.slot=OLD.slot AND OLD.uploader_people_id IS NOT NULL THEN NEW.uploader_people_id:=OLD.uploader_people_id; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE i.auth_user_id=NEW.uploader AND m.subsidiary_id=NEW.subsidiary_id AND m.member_slot=NEW.slot;
 IF pid IS NULL OR (NEW.uploader_people_id IS NOT NULL AND NEW.uploader_people_id<>pid) THEN RAISE EXCEPTION 'Uploader identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.uploader_people_id:=pid;
ELSE
 IF NEW.assigned_slot IS NULL THEN NEW.assigned_people_id:=NULL; RETURN NEW; END IF;
 IF TG_TABLE_SCHEMA='orbit_private' THEN sid:='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid; ELSE sid:=NEW.subsidiary_id; END IF;
 IF TG_OP='UPDATE' THEN IF NEW.assigned_slot IS NOT DISTINCT FROM OLD.assigned_slot AND OLD.assigned_people_id IS NOT NULL THEN NEW.assigned_people_id:=OLD.assigned_people_id; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE m.subsidiary_id=sid AND m.member_slot=NEW.assigned_slot;
 IF pid IS NULL THEN RAISE EXCEPTION 'Assignment identity missing' USING ERRCODE='42501'; END IF;
 IF TG_OP='INSERT' AND NEW.assigned_people_id IS NOT NULL AND NEW.assigned_people_id<>pid THEN RAISE EXCEPTION 'Assignment identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.assigned_people_id:=pid;
END IF; RETURN NEW; END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.bind_operational_people_identity() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER bind_operational_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.document_uploads FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_operational_people_identity();
CREATE TRIGGER bind_operational_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.intray_requests FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_operational_people_identity();
CREATE TRIGGER bind_operational_people_identity BEFORE INSERT OR UPDATE ON orbit_private.orbit_intray_retired_storage FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_operational_people_identity();
ALTER TABLE orbit_tenant_internal.document_uploads ALTER COLUMN uploader_people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.intray_requests ADD CONSTRAINT intray_people_assignment_parity CHECK ((assigned_slot IS NULL)=(assigned_people_id IS NULL));
ALTER TABLE orbit_private.orbit_intray_retired_storage ADD CONSTRAINT retired_intray_people_assignment_parity CHECK ((assigned_slot IS NULL)=(assigned_people_id IS NULL));