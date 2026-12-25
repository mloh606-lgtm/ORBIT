DO $t$ DECLARE g record; a jsonb; k text; before_grants jsonb; after_grants jsonb; BEGIN
SELECT m.subsidiary_id,m.email,i.auth_user_id,i.people_id,m.member_slot INTO STRICT g FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id WHERE s.status='active' AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL AND i.auth_user_id IS NOT NULL LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.auth_user_id,'email',g.email,'role','authenticated')::text,true);
SELECT jsonb_object_agg(z.perm,orbit_tenant_internal.has_assigned_authority(g.subsidiary_id,z.perm)) INTO before_grants FROM unnest(ARRAY['foreward','executive_nudge','nudge_override','intray_submission','attention']) z(perm);
UPDATE orbit_tenant_internal.memberships SET member_slot=NULL WHERE subsidiary_id=g.subsidiary_id AND email=g.email;
a:=orbit_core_adapter.actor_context(g.subsidiary_id);
IF a->>'people_id' IS DISTINCT FROM g.people_id::text THEN RAISE EXCEPTION 'Identity mismatch'; END IF;
SELECT jsonb_object_agg(z.perm,orbit_tenant_internal.has_assigned_authority(g.subsidiary_id,z.perm)) INTO after_grants FROM unnest(ARRAY['foreward','executive_nudge','nudge_override','intray_submission','attention']) z(perm);
IF before_grants IS DISTINCT FROM after_grants THEN RAISE EXCEPTION 'Grant mismatch'; END IF;
FOREACH k IN ARRAY ARRAY['foreward','executive_nudge','nudge_override','intray_submission','attention'] LOOP
BEGIN PERFORM orbit_core_adapter.actor_context(g.subsidiary_id,k); IF NOT (before_grants->>k)::boolean THEN RAISE EXCEPTION 'Unexpected grant'; END IF; EXCEPTION WHEN insufficient_privilege THEN IF (before_grants->>k)::boolean THEN RAISE EXCEPTION 'Unexpected denial'; END IF; END;
END LOOP;
BEGIN PERFORM orbit_tenant_internal.universal_activity_actor(g.subsidiary_id); RAISE EXCEPTION 'Legacy resolver unexpectedly accepted slotless member'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $t$; SELECT 'passed' slotless_status;