-- Execute only as one atomic transaction.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_workspace_transition(p_old jsonb, p_new jsonb, p_old_revision bigint, p_new_revision bigint)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$ BEGIN PERFORM orbit_private.validate_workspace_payload(p_new); PERFORM public.orbit_validate_projects(p_new); IF p_old IS NOT NULL THEN
IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_old->'customers') c WHERE EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(c->'opportunities','[]')) o WHERE jsonb_typeof(o->'deliveryProject')='object') AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_new->'customers') n WHERE n->>'id'=c->>'id')) THEN RAISE EXCEPTION 'Customer with delivery projects cannot be deleted' USING ERRCODE='23514'; END IF; IF p_new_revision IS DISTINCT FROM p_old_revision+1 THEN RAISE EXCEPTION 'Invalid workspace revision'; END IF; IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_old->'members') m WHERE NOT (m->>'id' IN ('m3','m4','m5','m6') AND m->>'name'='Member '||substring(m->>'id' from 2)) AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_new->'members') n WHERE n->>'id'=m->>'id')) THEN RAISE EXCEPTION 'Existing member records must be preserved'; END IF; END IF; END $function$
;
DO $cleanup$ DECLARE sid uuid:='4ebdda68-9486-42c4-9db3-1668b2784820'; w record; actor record; nextp jsonb; slots text[]:=ARRAY['m3','m4','m5','m6']; n bigint; BEGIN
SELECT i.auth_user_id,i.email INTO STRICT actor FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=sid AND m.active AND m.persona='admin' AND i.auth_user_id IS NOT NULL LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor.auth_user_id,'email',actor.email,'role','authenticated')::text,true);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(sid);
IF (SELECT count(*) FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=ANY(slots) AND x->>'name'='Member '||substring(x->>'id' from 2))<>4 OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships WHERE subsidiary_id=sid AND 'm'||member_slot=ANY(slots)) OR EXISTS(SELECT 1 FROM jsonb_each(w.payload) z(k,v) CROSS JOIN unnest(slots) slot WHERE k<>'members' AND v::text ~ ('"'||slot||'([|"]|$)')) THEN RAISE EXCEPTION 'Placeholder safety check failed'; END IF;
IF EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_state WHERE subsidiary_id=sid AND member_id=ANY(slots)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_ledger WHERE subsidiary_id=sid AND member_id=ANY(slots)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=sid AND holder_slot IN (3,4,5,6)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=sid AND assigned_slot IN (3,4,5,6)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.document_uploads WHERE subsidiary_id=sid AND slot IN (3,4,5,6)) THEN RAISE EXCEPTION 'Dependent records exist'; END IF;
nextp:=jsonb_set(w.payload,'{members}',(SELECT jsonb_agg(x ORDER BY ord) FROM jsonb_array_elements(w.payload->'members') WITH ORDINALITY z(x,ord) WHERE NOT (x->>'id'=ANY(slots))));
n:=orbit_tenant_internal.persist_validated_workspace(sid,w.revision,nextp);
IF n<>w.revision+1 OR (SELECT payload FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=sid) IS DISTINCT FROM nextp THEN RAISE EXCEPTION 'Persistence mismatch'; END IF;
END $cleanup$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_workspace_transition(p_old jsonb, p_new jsonb, p_old_revision bigint, p_new_revision bigint)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$ BEGIN PERFORM orbit_private.validate_workspace_payload(p_new); PERFORM public.orbit_validate_projects(p_new); IF p_old IS NOT NULL THEN
IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_old->'customers') c WHERE EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(c->'opportunities','[]')) o WHERE jsonb_typeof(o->'deliveryProject')='object') AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_new->'customers') n WHERE n->>'id'=c->>'id')) THEN RAISE EXCEPTION 'Customer with delivery projects cannot be deleted' USING ERRCODE='23514'; END IF; IF p_new_revision IS DISTINCT FROM p_old_revision+1 THEN RAISE EXCEPTION 'Invalid workspace revision'; END IF; IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_old->'members') m WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_new->'members') n WHERE n->>'id'=m->>'id')) THEN RAISE EXCEPTION 'Existing member records must be preserved'; END IF; END IF; END $function$
;
