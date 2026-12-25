CREATE OR REPLACE FUNCTION orbit_core_adapter.legacy_workspace_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE p jsonb:=p_payload; a jsonb; m jsonb; c jsonb; activities jsonb:='[]'; members jsonb:='[]'; customers jsonb:='[]';
BEGIN
FOR m IN SELECT value FROM jsonb_array_elements(p->'members') LOOP members:=members||jsonb_build_array(m||jsonb_build_object('id',orbit_core_adapter.member_slot(p_sid,m->>'id'))); END LOOP;
FOR a IN SELECT value FROM jsonb_array_elements(p->'activities') LOOP activities:=activities||jsonb_build_array(orbit_core_adapter.activity_deep_legacy_identity(p_sid,a)); END LOOP;
FOR c IN SELECT value FROM jsonb_array_elements(p->'customers') LOOP IF coalesce(c->>'relationshipOwner','')<>'' THEN c:=jsonb_set(c,'{relationshipOwner}',to_jsonb(orbit_core_adapter.member_slot(p_sid,c->>'relationshipOwner'))); END IF; customers:=customers||jsonb_build_array(c); END LOOP;
IF coalesce(p->>'activeUserId','')<>'' THEN p:=jsonb_set(p,'{activeUserId}',to_jsonb(orbit_core_adapter.member_slot(p_sid,p->>'activeUserId'))); END IF;
RETURN p||jsonb_build_object('members',members,'activities',activities,'customers',customers);
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.legacy_workspace_payload(uuid,jsonb) FROM PUBLIC,anon,authenticated;
DO $$ DECLARE g record; p jsonb; n int:=0; BEGIN FOR g IN SELECT s.id,orbit_tenant_internal.assemble_operational_payload_raw(s.id) payload FROM orbit_tenant_internal.subsidiaries s WHERE s.status IN ('active','legacy') LOOP p:=orbit_core_adapter.canonical_workspace_payload(g.id,g.payload); IF orbit_core_adapter.legacy_workspace_payload(g.id,p) IS DISTINCT FROM g.payload THEN RAISE EXCEPTION 'Roundtrip mismatch %',g.id; END IF; IF p::text ~ '"m[0-9]+([|"]|$)' THEN RAISE EXCEPTION 'Residual slot'; END IF; n:=n+1; END LOOP; IF n<>2 THEN RAISE EXCEPTION 'Unexpected scope count %',n; END IF; END $$; SELECT 'passed' workspace_roundtrip;