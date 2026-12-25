DO $t$ DECLARE g record; w record; tok uuid; r jsonb; a jsonb; target text; original jsonb; BEGIN
SELECT m.subsidiary_id,i.auth_user_id,i.email,i.people_id,o.record_id INTO STRICT g FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id JOIN orbit_tenant_internal.operational_records o ON o.subsidiary_id=m.subsidiary_id AND o.collection='activities' AND o.body->>'createdBy'='m'||m.member_slot WHERE s.status='active' AND m.active AND m.persona='admin' AND i.auth_user_id IS NOT NULL AND coalesce(o.body->>'status','') NOT IN ('Done','Cancelled') AND coalesce(o.body->>'stage','') NOT IN ('Done','Cancelled') LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.auth_user_id,'email',g.email,'role','authenticated')::text,true);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(g.subsidiary_id);
target:=orbit_core_adapter.member_slot(g.subsidiary_id,g.people_id::text);
tok:=gen_random_uuid(); PERFORM orbit_tenant_internal.activity_lease(g.subsidiary_id,g.record_id,tok,'acquire');
r:=orbit_tenant_internal.lifecycle(g.subsidiary_id,w.revision,g.record_id,tok,'assign',jsonb_build_object('ownerId',target));
SELECT body INTO STRICT a FROM orbit_tenant_internal.operational_records WHERE subsidiary_id=g.subsidiary_id AND collection='activities' AND record_id=g.record_id;
IF a->>'ownerId' IS DISTINCT FROM target OR a->>'assignedBy' IS DISTINCT FROM target OR (r->>'revision')::bigint<>w.revision+1 THEN RAISE EXCEPTION 'Assignment mismatch'; END IF;
tok:=gen_random_uuid(); PERFORM orbit_tenant_internal.activity_lease(g.subsidiary_id,g.record_id,tok,'acquire');
r:=orbit_tenant_internal.lifecycle(g.subsidiary_id,w.revision+1,g.record_id,tok,'complete','{}');
SELECT body->'completion' INTO STRICT original FROM orbit_tenant_internal.operational_records WHERE subsidiary_id=g.subsidiary_id AND collection='activities' AND record_id=g.record_id;
tok:=gen_random_uuid(); PERFORM orbit_tenant_internal.activity_lease(g.subsidiary_id,g.record_id,tok,'acquire');
r:=orbit_tenant_internal.lifecycle(g.subsidiary_id,w.revision+2,g.record_id,tok,'reopen','{}');
SELECT body INTO STRICT a FROM orbit_tenant_internal.operational_records WHERE subsidiary_id=g.subsidiary_id AND collection='activities' AND record_id=g.record_id;
IF a->>'status' IS DISTINCT FROM 'Planned' OR a->'completion' IS DISTINCT FROM original OR a->'reopenHistory'->-1->>'completionId' IS DISTINCT FROM original->>'id' OR (r->>'revision')::bigint<>w.revision+3 THEN RAISE EXCEPTION 'Reopening mismatch'; END IF;
END $t$; SELECT 'passed' lifecycle_chain;