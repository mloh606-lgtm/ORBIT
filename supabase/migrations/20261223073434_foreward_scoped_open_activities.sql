-- Group-level read of minimal open-activity details; no documents, no payload export.
CREATE FUNCTION orbit_tenant_internal.foreward_open_activities(p_subsidiary uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE a record; result jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary AND w.status='active' AND w.persona='admin' AND w.executive_role IN ('ceo','coo');
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=p_subsidiary) THEN RAISE EXCEPTION 'ORBIT_EXECUTIVE_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',r.record_id,'title',r.body->>'title','date',r.body->>'date','status',r.body->>'status','owner',coalesce(m.body->>'name',r.body->>'ownerId'),'pending',EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(r.body->'nudges','[]')) n WHERE n->>'to'=coalesce(nullif(r.body->>'ownerId',''),r.body->>'createdBy') AND coalesce(n->>'seen','false')='false')) ORDER BY r.ordinal),'[]') INTO result
 FROM orbit_tenant_internal.operational_records r LEFT JOIN orbit_tenant_internal.operational_records m ON m.subsidiary_id=r.subsidiary_id AND m.collection='members' AND m.record_id=coalesce(nullif(r.body->>'ownerId',''),r.body->>'createdBy')
 WHERE r.subsidiary_id=p_subsidiary AND r.collection='activities' AND coalesce(r.body->>'status','')!~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND coalesce(r.body->>'stage','')!~* '^(done|completed?|closed|cancelled|canceled|archived)$';
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'name',a.name,'executive_role',a.executive_role,'activities',result);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.foreward_open_activities(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.foreward_open_activities(uuid) TO authenticated;
CREATE FUNCTION public.foreward_subsidiary_open_activities_v1(p_subsidiary uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.foreward_open_activities(p_subsidiary)$$;
REVOKE ALL ON FUNCTION public.foreward_subsidiary_open_activities_v1(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.foreward_subsidiary_open_activities_v1(uuid) TO authenticated;
-- Add status for routing without guessing a legacy subsidiary by its name.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.group_overview() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 WITH metrics AS (
 SELECT a.subsidiary_id,a.name,a.executive_role,a.status,count(r.body) AS activities,
 count(r.body) FILTER(WHERE NOT(coalesce(btrim(r.body->>'status'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(btrim(r.body->>'stage'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$')) AS open_activities
 FROM orbit_tenant_internal.authorized_workspaces() a JOIN orbit_tenant_internal.current_record_sets s ON s.subsidiary_id=a.subsidiary_id
 LEFT JOIN orbit_tenant_internal.operational_records r ON r.subsidiary_id=a.subsidiary_id AND r.collection='activities'
 WHERE a.executive_role IN ('ceo','coo') AND a.persona='admin'
 GROUP BY a.subsidiary_id,a.name,a.executive_role,a.status
 )
 SELECT jsonb_build_object('group','PipoNex Group','subsidiaries',coalesce(jsonb_agg(to_jsonb(m) ORDER BY m.name),'[]'::jsonb),'total_activities',coalesce(sum(m.activities),0),'open_activities',coalesce(sum(m.open_activities),0)) FROM metrics m
$$;
