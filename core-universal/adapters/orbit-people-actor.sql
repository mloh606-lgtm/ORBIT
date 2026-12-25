CREATE OR REPLACE FUNCTION orbit_tenant_internal.universal_people_actor(sid uuid)
RETURNS TABLE(persona text,people_id uuid,email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $f$
BEGIN
RETURN QUERY SELECT m.persona,i.people_id,i.email FROM orbit_tenant_internal.subsidiaries s JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id JOIN orbit_tenant_internal.identities i ON i.email=m.email
WHERE s.id=sid AND (s.status='active' OR (s.status='legacy' AND s.name='NexPipo')) AND m.active AND m.persona<>'observer' AND i.people_id IS NOT NULL AND auth.uid() IS NOT NULL AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email') FOR SHARE OF s,m,i;
IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.universal_people_actor(uuid) FROM PUBLIC,anon,authenticated;
