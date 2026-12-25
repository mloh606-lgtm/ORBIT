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
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor,member_people_id)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),aid,ttl,e.event,e.delta_quarters,e.reason,auth.uid(),e.member_id
 FROM orbit_core.cookie_reconciliation_events(old.activity_id IS NOT NULL,old.member_people_id,old.quarters,old.status,old.reasons,orbit_core_adapter.people_id(sid,own),units,st,reasons,opening,false) e ORDER BY e.event_order;
 insert into orbit_tenant_internal.cookie_state(subsidiary_id,activity_id,member_id,title,quarters,status,reasons,member_people_id) values(sid,aid,own,ttl,units,st,reasons,orbit_core_adapter.people_id(sid,own)) on conflict(subsidiary_id,activity_id) do update set member_id=excluded.member_id,member_people_id=excluded.member_people_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from orbit_tenant_internal.cookie_state where subsidiary_id=sid and not(activity_id=any(seen_ids)) loop
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor,member_people_id)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),old.activity_id,old.title,e.event,e.delta_quarters,e.reason,auth.uid(),e.member_id
 FROM orbit_core.cookie_reconciliation_events(true,old.member_people_id,old.quarters,old.status,old.reasons,NULL,NULL,NULL,NULL,false,true) e ORDER BY e.event_order;delete from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=old.activity_id;
 end loop;
end$function$
;
