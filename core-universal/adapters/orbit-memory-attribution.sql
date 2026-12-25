CREATE OR REPLACE FUNCTION orbit_activity_internal.memory_actor_guard_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE pid uuid;
BEGIN
IF new.kind NOT IN ('Activity created','Checklist updated','Completion submitted','Progress update') THEN RETURN new; END IF;
IF new.actor_slot IS NULL OR new.actor_slot !~ '^m[0-9]+$' THEN RETURN new; END IF;
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
WHERE m.subsidiary_id=new.subsidiary_id AND 'm'||m.member_slot=new.actor_slot AND (m.created_at<=new.created_at OR (m.created_at IS NULL AND m.active AND m.persona<>'observer' AND i.auth_user_id=auth.uid() AND lower(i.email)=lower(auth.jwt()->>'email') AND new.actor_people_id=i.people_id AND new.created_at>=transaction_timestamp() AND new.created_at<=clock_timestamp()));
IF pid IS NULL OR (new.actor_people_id IS NOT NULL AND new.actor_people_id<>pid) THEN RAISE EXCEPTION 'Operational event People identity mismatch' USING ERRCODE='42501'; END IF;
new.actor_people_id:=pid; RETURN new;
END $f$;
REVOKE ALL ON FUNCTION orbit_activity_internal.memory_actor_guard_v1() FROM PUBLIC,anon,authenticated;
