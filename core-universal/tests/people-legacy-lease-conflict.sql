DO $t$ DECLARE g record; h record; tok uuid:=gen_random_uuid(); a jsonb; p jsonb; pos bigint; rev bigint; BEGIN
SELECT s.id sid,i.auth_user_id,i.email,m.member_slot INTO STRICT g FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id WHERE s.name='NexPipo' AND m.active AND i.auth_user_id IS NOT NULL AND m.persona='admin' LIMIT 1;
SELECT i.auth_user_id,i.email INTO STRICT h FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=g.sid AND m.active AND i.auth_user_id IS NOT NULL AND i.auth_user_id<>g.auth_user_id LIMIT 1;
SELECT payload,revision INTO p,rev FROM public.orbit_workspace WHERE id='main' FOR UPDATE;
SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(p->'activities') WITH ORDINALITY x(item,ord) WHERE x.item->>'status' NOT IN ('Done','Cancelled') LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.auth_user_id,'email',g.email,'role','authenticated')::text,true);
PERFORM orbit_tenant_internal.mutate_edit_lease(g.sid,a->>'id',g.auth_user_id,g.member_slot,tok,'acquire');
IF NOT EXISTS(SELECT 1 FROM orbit_edit_internal.lease_read WHERE activity_id=a->>'id' AND holder_uid=g.auth_user_id AND tab_token=tok) THEN RAISE EXCEPTION 'Lease not visible'; END IF;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',h.auth_user_id,'email',h.email,'role','authenticated')::text,true);
PERFORM set_config('orbit.activity_edit_activity','',true); PERFORM set_config('orbit.activity_edit_token','',true);
BEGIN UPDATE public.orbit_workspace SET payload=jsonb_set(p,ARRAY['activities',(pos-1)::text,'title'],to_jsonb('Conflict certification'::text)),revision=rev+1 WHERE id='main'; RAISE EXCEPTION 'Conflict accepted'; EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'ORBIT_ACTIVITY_LOCKED:%' THEN RAISE; END IF; END;
IF NOT EXISTS(SELECT 1 FROM public.orbit_workspace WHERE id='main' AND revision=rev AND payload=p) THEN RAISE EXCEPTION 'Baseline changed'; END IF;
END $t$; SELECT 'passed' legacy_conflict;