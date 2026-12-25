DO $t$ DECLARE g record; a jsonb; p jsonb; pos bigint; before_n bigint; pid uuid; BEGIN
SELECT s.id sid,w.payload,i.auth_user_id,i.email INTO STRICT g FROM orbit_tenant_internal.subsidiaries s JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=s.id JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id JOIN orbit_tenant_internal.identities i USING(email) WHERE s.status='active' AND m.active AND m.persona='admin' AND i.auth_user_id IS NOT NULL AND jsonb_array_length(w.payload->'activities')>0 LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.auth_user_id,'email',g.email,'role','authenticated')::text,true);
SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(g.payload->'activities') WITH ORDINALITY x(item,ord) LIMIT 1;
SELECT member_people_id INTO STRICT pid FROM orbit_tenant_internal.cookie_state WHERE subsidiary_id=g.sid AND activity_id=a->>'id';
SELECT count(*) INTO before_n FROM orbit_tenant_internal.cookie_ledger WHERE subsidiary_id=g.sid;
p:=jsonb_set(g.payload,ARRAY['activities',(pos-1)::text],a||'{"status":"Done","stage":"Done","progress":100}'::jsonb);
PERFORM orbit_tenant_internal.reconcile_scoped_cookies(g.sid,p,false);
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_state WHERE subsidiary_id=g.sid AND activity_id=a->>'id' AND member_people_id=pid AND status='Done') THEN RAISE EXCEPTION 'Done state mismatch'; END IF;
PERFORM orbit_tenant_internal.reconcile_scoped_cookies(g.sid,g.payload,false);
IF (SELECT count(*) FROM orbit_tenant_internal.cookie_ledger WHERE subsidiary_id=g.sid)<=before_n THEN RAISE EXCEPTION 'No ledger events'; END IF;
IF EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_ledger l WHERE l.subsidiary_id=g.sid AND l.activity_id=a->>'id' AND l.member_people_id IS DISTINCT FROM pid) THEN RAISE EXCEPTION 'Ledger identity mismatch'; END IF;
END $t$; SELECT 'passed' cookie_writer;