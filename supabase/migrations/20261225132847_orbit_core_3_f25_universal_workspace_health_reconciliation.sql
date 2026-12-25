CREATE FUNCTION orbit_tenant_internal.health_request_records(p_subsidiary uuid)
RETURNS TABLE(id uuid,title text,description text,status text,assigned_slot smallint,created_at timestamptz,updated_at timestamptz,due_date date,activity_id text,version bigint)
LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT t.id,t.title,t.description,t.status,t.assigned_slot,t.created_at,t.updated_at,t.due_date,NULL::text,NULL::bigint
 FROM public.orbit_intray t WHERE EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.status='legacy' AND s.name='NexPipo')
 UNION ALL
 SELECT t.id,t.title,t.description,t.status,t.assigned_slot,t.created_at,t.updated_at,t.due_date,t.activity_id,t.version
 FROM orbit_tenant_internal.intray_requests t WHERE t.subsidiary_id=p_subsidiary AND t.attention_activity_id IS NULL
$$;
CREATE FUNCTION orbit_tenant_internal.health_activity_link(p_activity jsonb,p_request uuid,p_activity_id text,p_legacy boolean)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT coalesce(orbit_tenant_internal.intray_compat_link_matches(p_activity,p_request) OR (NOT p_legacy AND p_activity->>'id'=p_activity_id),false)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.health_request_records(uuid),orbit_tenant_internal.health_activity_link(jsonb,uuid,text,boolean) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.orbit_workspace_health_v1(p_subsidiary uuid)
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
 SELECT (details->>'request_id')::uuid request_id,details->>'action' action,details->>'reason' reason,created_at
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
CREATE FUNCTION public.orbit_reconcile_request_v1(p_subsidiary uuid,p_id uuid,p_action text,p_reason text,p_expected_revision bigint,p_expected_updated_at timestamptz,p_expected_version bigint DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; s record; payload jsonb; rev bigint; t record; n bigint; activity jsonb; lead_slot integer; next_status text; legacy boolean;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
 IF actor.persona<>'admin' OR NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 IF length(btrim(coalesce(p_reason,''))) NOT BETWEEN 5 AND 1000 OR p_action IS NULL OR p_action NOT IN ('complete_routing','reopen_request') THEN RAISE EXCEPTION 'Invalid reconciliation command' USING ERRCODE='22023'; END IF;
 SELECT status INTO STRICT s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary; legacy:=s.status='legacy';
 IF legacy THEN
  SELECT w.payload,w.revision INTO payload,rev FROM public.orbit_workspace w WHERE w.id='main' FOR UPDATE;
 ELSE
  SELECT w.payload,w.revision INTO payload,rev FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=p_subsidiary AND w.activated_at IS NOT NULL FOR UPDATE;
 END IF;
 IF NOT FOUND OR rev IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'Workspace changed; refresh health check' USING ERRCODE='40001'; END IF;
 IF legacy THEN PERFORM 1 FROM public.orbit_intray WHERE id=p_id FOR UPDATE;
 ELSE PERFORM 1 FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE; END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501'; END IF;
 SELECT * INTO STRICT t FROM orbit_tenant_internal.health_request_records(p_subsidiary) q WHERE q.id=p_id;
 IF t.updated_at IS DISTINCT FROM p_expected_updated_at OR (NOT legacy AND t.version IS DISTINCT FROM p_expected_version) THEN RAISE EXCEPTION 'Request changed; refresh health check' USING ERRCODE='40001'; END IF;
 SELECT count(*) INTO n FROM jsonb_array_elements(payload->'activities') v WHERE orbit_tenant_internal.health_activity_link(v,p_id,t.activity_id,legacy);
 IF p_action='complete_routing' THEN
  IF t.status<>'In-tray' OR n<>1 THEN RAISE EXCEPTION 'Request is not eligible for completion'; END IF;
  SELECT v INTO STRICT activity FROM jsonb_array_elements(payload->'activities') v WHERE orbit_tenant_internal.health_activity_link(v,p_id,t.activity_id,legacy);
  IF NOT legacy AND activity->>'sourceIntrayId' IS DISTINCT FROM p_id::text THEN RAISE EXCEPTION 'Linked activity has no valid request identity'; END IF;
  IF coalesce(activity->>'ownerId','') !~ '^m[1-9][0-9]{0,4}$' OR nullif(activity->>'id','') IS NULL THEN RAISE EXCEPTION 'Linked activity has no valid lead or identity'; END IF;
  lead_slot:=substring(activity->>'ownerId' from 2)::integer;
  IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.member_slot=lead_slot AND m.active AND m.persona<>'observer') THEN RAISE EXCEPTION 'Linked activity lead is inactive'; END IF;
  next_status:='Organised';
 ELSE
  IF t.status<>'Organised' OR n<>0 THEN RAISE EXCEPTION 'Request is not eligible for reopening'; END IF;
  next_status:='In-tray';
 END IF;
 IF legacy THEN
  UPDATE public.orbit_intray SET status=next_status,category=CASE WHEN next_status='Organised' THEN 'General work' ELSE 'Uncategorised' END,assigned_slot=lead_slot,organised_at=CASE WHEN next_status='Organised' THEN now() ELSE NULL END,updated_at=now() WHERE id=p_id;
 ELSE
  UPDATE orbit_tenant_internal.intray_requests SET status=next_status,activity_id=CASE WHEN next_status='Organised' THEN activity->>'id' ELSE NULL END,category=CASE WHEN next_status='Organised' THEN 'General work' ELSE 'Uncategorised' END,assigned_slot=lead_slot,organised_at=CASE WHEN next_status='Organised' THEN now() ELSE NULL END,updated_at=now(),version=version+1 WHERE subsidiary_id=p_subsidiary AND id=p_id;
 END IF;
 PERFORM orbit_tenant_internal.record_subsidiary_audit(actor.email,'intray_reconciliation',jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'action',p_action,'reason',btrim(p_reason),'before_status',t.status,'after_status',next_status,'prior_activity_id',t.activity_id,'activity_id',activity->>'id','workspace_revision',rev,'prior_version',t.version));
 RETURN 'Reconciliation recorded';
END $$;
REVOKE ALL ON FUNCTION public.orbit_workspace_health_v1(uuid),public.orbit_reconcile_request_v1(uuid,uuid,text,text,bigint,timestamptz,bigint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_workspace_health_v1(uuid),public.orbit_reconcile_request_v1(uuid,uuid,text,text,bigint,timestamptz,bigint) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_system_health() RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$ SELECT public.orbit_workspace_health_v1((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy' AND name='NexPipo')) $$;
CREATE OR REPLACE FUNCTION public.orbit_reconcile_request(p_id uuid,p_action text,p_reason text,p_expected_revision bigint,p_expected_updated_at timestamptz) RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$ SELECT public.orbit_reconcile_request_v1((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy' AND name='NexPipo'),p_id,p_action,p_reason,p_expected_revision,p_expected_updated_at,NULL) $$;