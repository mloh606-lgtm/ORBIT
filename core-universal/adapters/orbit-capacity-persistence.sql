CREATE OR REPLACE FUNCTION orbit_tenant_internal.reconcile_scoped_cookies(sid uuid, payload jsonb, opening boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a jsonb; old orbit_tenant_internal.cookie_state%rowtype; aid text; own text; ttl text; st text; reasons text[]; units int; t timestamptz:=clock_timestamp(); seen_ids text[]:='{}'; 
begin
perform pg_advisory_xact_lock(hashtextextended('orbit-cookie:'||sid::text,0));
for a in select value from jsonb_array_elements(case when jsonb_typeof(payload->'activities')='array' then payload->'activities' else '[]'::jsonb end) loop
 aid:=a->>'id';own:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');ttl:=coalesce(a->>'title','Untitled');if aid is null or own is null or NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'members') x WHERE x->>'id'=own) or aid=any(seen_ids) then continue;end if;

 seen_ids:=array_append(seen_ids,aid);SELECT c.cookie_status,c.cookie_reasons,c.cookie_quarters INTO st,reasons,units FROM orbit_core.cookie_activity_condition(orbit_core_adapter.activity_deep_identity(sid,a),t,'Asia/Kuala_Lumpur') c;
 select * into old from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=aid;
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),aid,ttl,e.event,e.delta_quarters,e.reason,auth.uid()
 FROM orbit_core.cookie_reconciliation_events(old.activity_id IS NOT NULL,CASE WHEN old.member_id IS NOT NULL THEN orbit_core_adapter.people_id(sid,old.member_id) END,old.quarters,old.status,old.reasons,orbit_core_adapter.people_id(sid,own),units,st,reasons,opening,false) e ORDER BY e.event_order;
 insert into orbit_tenant_internal.cookie_state values(sid,aid,own,ttl,units,st,reasons) on conflict(subsidiary_id,activity_id) do update set member_id=excluded.member_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from orbit_tenant_internal.cookie_state where subsidiary_id=sid and not(activity_id=any(seen_ids)) loop
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),old.activity_id,old.title,e.event,e.delta_quarters,e.reason,auth.uid()
 FROM orbit_core.cookie_reconciliation_events(true,orbit_core_adapter.people_id(sid,old.member_id),old.quarters,old.status,old.reasons,NULL,NULL,NULL,NULL,false,true) e ORDER BY e.event_order;delete from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=old.activity_id;
 end loop;
end$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_capacity(p_subsidiary uuid, p_revision bigint DEFAULT NULL::bigint, p_days integer DEFAULT NULL::integer, p_points numeric DEFAULT NULL::numeric, p_recovery integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record; b orbit_tenant_internal.unified_capacity_baselines%rowtype; writing boolean:=p_revision IS NOT NULL OR p_days IS NOT NULL OR p_points IS NOT NULL OR p_recovery IS NOT NULL; sid uuid;
BEGIN
SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
sid:=CASE WHEN a.status='legacy' THEN NULL ELSE p_subsidiary END;
IF a.status<>'legacy' THEN PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary); END IF;
IF writing THEN
SELECT * INTO STRICT a FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
IF a.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
IF NOT coalesce(orbit_core.valid_capacity_baseline(p_revision,p_days,p_points,p_recovery),false) THEN RAISE EXCEPTION 'Invalid planning baseline' USING ERRCODE='22023'; END IF;
SELECT * INTO b FROM orbit_tenant_internal.update_capacity_baseline(sid,p_revision,p_days,p_points,p_recovery,auth.uid());
IF NOT FOUND THEN RAISE EXCEPTION 'Baseline changed; reload before saving' USING ERRCODE='40001'; END IF;
PERFORM orbit_tenant_internal.record_subsidiary_audit(a.email,'capacity_baseline_updated',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',b.revision,'days',b.days,'points',b.points,'recovery',b.recovery));
ELSE
SELECT * INTO b FROM orbit_tenant_internal.unified_capacity_baselines WHERE scope_key=coalesce(sid::text,'legacy') AND subsidiary_id IS NOT DISTINCT FROM sid;
IF NOT FOUND THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',30,'points',20,'recovery',0,'revision',0); END IF;
END IF;
RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',b.days,'points',b.points,'recovery',b.recovery,'revision',b.revision);
END $function$
;
