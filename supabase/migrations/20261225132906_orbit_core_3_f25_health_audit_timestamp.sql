CREATE OR REPLACE FUNCTION orbit_tenant_internal.health_request_records(p_subsidiary uuid)
RETURNS TABLE(id uuid,title text,description text,status text,assigned_slot smallint,created_at timestamptz,updated_at timestamptz,due_date date,activity_id text,version bigint)
LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT t.id,t.title,t.description,t.status,t.assigned_slot,t.created_at,t.updated_at,t.due_date,NULL::text,NULL::bigint
 FROM public.orbit_intray t WHERE EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.status='legacy' AND s.name='NexPipo')
 UNION ALL
 SELECT t.id,t.title,t.description,t.status,t.assigned_slot,t.created_at,t.updated_at,t.due_date,t.activity_id,t.version
 FROM orbit_tenant_internal.intray_requests t WHERE t.subsidiary_id=p_subsidiary AND t.attention_activity_id IS NULL AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.status='active')
$$;
CREATE OR REPLACE FUNCTION public.orbit_workspace_health_v1(p_subsidiary uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE s orbit_tenant_internal.subsidiaries%ROWTYPE; payload jsonb; rev bigint; validation_error text; result jsonb; recovery jsonb; legacy boolean;
BEGIN
 IF NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 SELECT * INTO STRICT s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary; legacy:=s.status='legacy';
 SELECT r.revision,orbit_tenant_internal.assemble_operational_payload(r.subsidiary_id) INTO rev,payload FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=p_subsidiary;
 IF NOT FOUND OR payload IS NULL THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501'; END IF;
 BEGIN PERFORM orbit_private.validate_workspace_payload(payload); EXCEPTION WHEN OTHERS THEN validation_error:=SQLERRM; END;
 BEGIN recovery:=orbit_tenant_internal.universal_recovery_status(p_subsidiary); EXCEPTION WHEN insufficient_privilege OR no_data_found THEN recovery:=NULL; END;
 WITH a AS (SELECT value v FROM jsonb_array_elements(CASE WHEN jsonb_typeof(payload->'activities')='array' THEN payload->'activities' ELSE '[]'::jsonb END)),
 c AS (SELECT value v FROM jsonb_array_elements(CASE WHEN jsonb_typeof(payload->'customers')='array' THEN payload->'customers' ELSE '[]'::jsonb END)),
 t AS (SELECT * FROM orbit_tenant_internal.health_request_records(p_subsidiary)),
 links AS (
 SELECT t.*,(SELECT count(*) FROM a WHERE orbit_tenant_internal.health_activity_link(a.v,t.id,t.activity_id,legacy)) linked_count,
 (SELECT v FROM a WHERE orbit_tenant_internal.health_activity_link(a.v,t.id,t.activity_id,legacy) LIMIT 1) linked_activity,
 (legacy OR EXISTS(SELECT 1 FROM a WHERE orbit_tenant_internal.intray_strict_link_matches(a.v,t.id,t.activity_id))) strict_match
 FROM t),
 exceptions AS(SELECT * FROM links WHERE (status='In-tray' AND linked_count>0) OR (status='Organised' AND (linked_count<>1 OR NOT strict_match))),
 actions AS (
 SELECT (details->>'request_id')::uuid request_id,details->>'action' action,details->>'reason' reason,recorded_at AS created_at
 FROM orbit_tenant_internal.audit WHERE action='intray_reconciliation' AND details->>'subsidiary_id'=p_subsidiary::text
 UNION ALL SELECT request_id,action,reason,created_at FROM orbit_private.reconciliation_log WHERE legacy
 ),
 recent AS (SELECT * FROM actions ORDER BY created_at DESC LIMIT 30)
 SELECT jsonb_build_object('subsidiary_id',p_subsidiary,'name',s.name,'status',s.status,'checked_at',now(),'revision',rev,
 'activities',(SELECT count(*) FROM a),'customers',(SELECT count(*) FROM c),
 'admins',(SELECT count(*) FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona='admin'),
 'validation_error',validation_error,
 'duplicate_activities',(SELECT count(*)-count(DISTINCT v->>'id') FROM a),'duplicate_customers',(SELECT count(*)-count(DISTINCT v->>'id') FROM c),
 'invalid_customer_links',(SELECT count(*) FROM a WHERE coalesce(v->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM c WHERE c.v->>'id'=a.v->>'customerId')),
 'orphan_workpacks',(SELECT count(*) FROM jsonb_array_elements(coalesce(payload->'privateDocuments','[]'::jsonb)) d CROSS JOIN LATERAL jsonb_array_elements(coalesce(d->'workpackLinks','[]'::jsonb)) l WHERE lower(coalesce(d->>'visibility','private'))<>'private' AND NOT EXISTS(SELECT 1 FROM a WHERE a.v->>'id'=l->>'activityId')),
 'orphan_activity_requests',(SELECT count(*) FROM a WHERE coalesce(v->>'sourceIntrayId','')<>'' AND NOT EXISTS(SELECT 1 FROM t WHERE t.id::text=a.v->>'sourceIntrayId')),
 'pending',(SELECT count(*) FROM t WHERE status='In-tray'),
 'exceptions',coalesce((SELECT jsonb_agg(to_jsonb(e) ORDER BY e.created_at) FROM exceptions e),'[]'::jsonb),
 'recovery',recovery,'history',coalesce((SELECT jsonb_agg(to_jsonb(h) ORDER BY h.created_at DESC) FROM recent h),'[]'::jsonb))
 INTO result;
 RETURN result;
END $$;
