DO $t$ DECLARE g record; k text; expected boolean; actual boolean; n int:=0; target record; BEGIN
FOR g IN SELECT DISTINCT m.subsidiary_id,i.auth_user_id,i.email FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id WHERE m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL AND i.auth_user_id IS NOT NULL AND s.status IN ('active','legacy') LOOP
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.auth_user_id,'email',g.email,'role','authenticated')::text,true);
FOREACH k IN ARRAY ARRAY['foreward','executive_nudge','nudge_override','intray_submission','attention'] LOOP
expected:=orbit_tenant_internal.has_assigned_authority(g.subsidiary_id,k);
BEGIN PERFORM orbit_core_adapter.actor_context(g.subsidiary_id,k); actual:=true; EXCEPTION WHEN insufficient_privilege THEN actual:=false; END;
IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Authority parity mismatch'; END IF; n:=n+1;
END LOOP;
expected:=orbit_tenant_internal.has_assigned_authority(g.subsidiary_id,'executive_nudge') AND orbit_tenant_internal.has_assigned_authority(g.subsidiary_id,'nudge_override');
BEGIN PERFORM orbit_core_adapter.nudge_actor_context(g.subsidiary_id,'nudge_override'); actual:=true; EXCEPTION WHEN insufficient_privilege THEN actual:=false; END;
IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Override mismatch'; END IF; n:=n+1;
FOR target IN SELECT s.id FROM orbit_tenant_internal.subsidiaries s WHERE s.id<>g.subsidiary_id AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=s.id AND m.email=g.email AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL) LOOP
BEGIN PERFORM orbit_core_adapter.actor_context(target.id); RAISE EXCEPTION 'Cross scope allowed' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END; n:=n+1;
END LOOP;
END LOOP;
IF n=0 THEN RAISE EXCEPTION 'No fixtures'; END IF;
PERFORM set_config('orbit_core_test.authority_cases',n::text,true);
END $t$;
SELECT current_setting('orbit_core_test.authority_cases')::int passed;
