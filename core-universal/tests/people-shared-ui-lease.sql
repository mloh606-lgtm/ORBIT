DO $t$ DECLARE g record; tok uuid:=gen_random_uuid(); r jsonb; p jsonb; a jsonb; pos bigint; BEGIN
SELECT m.subsidiary_id,i.auth_user_id,i.email,w.revision,w.payload INTO STRICT g FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=s.id WHERE s.status='active' AND m.active AND m.persona='admin' AND i.auth_user_id IS NOT NULL AND jsonb_array_length(w.payload->'activities')>0 LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.auth_user_id,'email',g.email,'role','authenticated')::text,true);
SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(g.payload->'activities') WITH ORDINALITY x(item,ord) LIMIT 1;
p:=jsonb_set(g.payload,ARRAY['activities',(pos-1)::text,'title'],to_jsonb('Lease certification edit'::text));
BEGIN PERFORM orbit_tenant_internal.shared_ui_write(g.subsidiary_id,g.revision,p,a->>'id',tok); RAISE EXCEPTION 'Missing lease accepted'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM NOT LIKE '%LOCKED%' THEN RAISE; END IF; END;
r:=orbit_tenant_internal.shared_ui_lease(g.subsidiary_id,a->>'id',tok,'acquire'); IF r->>'acquired' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Acquire failed'; END IF;
BEGIN PERFORM orbit_tenant_internal.shared_ui_write(g.subsidiary_id,g.revision,p,a->>'id',gen_random_uuid()); RAISE EXCEPTION 'Wrong token accepted'; EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM NOT LIKE '%LOCKED%' THEN RAISE; END IF; END;
PERFORM orbit_tenant_internal.shared_ui_write(g.subsidiary_id,g.revision,p,a->>'id',tok);
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.operational_records WHERE subsidiary_id=g.subsidiary_id AND collection='activities' AND record_id=a->>'id' AND body->>'title'='Lease certification edit') THEN RAISE EXCEPTION 'Persist mismatch'; END IF;
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.current_record_sets WHERE subsidiary_id=g.subsidiary_id AND revision=g.revision+1) THEN RAISE EXCEPTION 'Revision mismatch'; END IF;
END $t$; SELECT 'passed' shared_write;