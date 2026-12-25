CREATE OR REPLACE FUNCTION orbit_tenant_internal.recovery_candidate(p_sid uuid, p_current jsonb, p_target jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE k text; nextp jsonb:=p_current; a jsonb;b jsonb;
 mutable text[]:=ARRAY['title','type','customerId','startDate','date','time','priority','storyPoints','location','notes'];
BEGIN
 FOR k IN SELECT unnest(ARRAY['customers','activities','notes']) LOOP
  IF jsonb_typeof(p_target->k) IS DISTINCT FROM 'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x WHERE jsonb_typeof(x) IS DISTINCT FROM 'object' OR coalesce(x->>'id','')!~'^[A-Za-z0-9_-]{1,200}$') OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'Invalid recovery collection';END IF;
  nextp:=jsonb_set(nextp,ARRAY[k],p_target->k);
 END LOOP;
 PERFORM orbit_tenant_internal.validate_recovery_collections(nextp); PERFORM orbit_core.validate_recovery_activity_history(p_current,nextp); PERFORM orbit_tenant_internal.validate_recovery_document_links(p_current,nextp); PERFORM orbit_tenant_internal.validate_recovery_intray_links(p_sid,p_current,nextp);
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests r WHERE r.subsidiary_id=p_sid AND r.status='Organised' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE orbit_tenant_internal.intray_strict_link_matches(x,r.id,r.activity_id))) THEN RAISE EXCEPTION 'Restore would break In-tray links';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE coalesce(x->>'title','')='' OR coalesce(x->>'date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (coalesce(x->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') c WHERE c->>'id'=x->>'customerId')) OR (coalesce(x->>'projectId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p_current->'projects','[]')) p WHERE p->>'id'=x->>'projectId')) OR EXISTS(SELECT 1 FROM unnest(ARRAY['ownerId','coLeadId','createdBy','assignedBy']) field WHERE coalesce(x->>field,'')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_current->'members') m WHERE m->>'id'=x->>field))) THEN RAISE EXCEPTION 'Restore would introduce invalid references';END IF;
 FOR b IN SELECT value FROM jsonb_array_elements(nextp->'activities') LOOP PERFORM (b->>'date')::date;END LOOP;
 IF pg_column_size(nextp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
 RETURN nextp;
END $function$
;
