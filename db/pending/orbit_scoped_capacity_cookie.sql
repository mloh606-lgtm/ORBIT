-- Additive subsidiary capacity and cookie ledger. No existing NexPipo table is modified.
CREATE TABLE orbit_tenant_internal.capacity_baselines(
 subsidiary_id uuid PRIMARY KEY REFERENCES orbit_tenant_internal.subsidiaries(id),
 days integer NOT NULL DEFAULT 30 CHECK(days BETWEEN 1 AND 365),
 points numeric NOT NULL DEFAULT 20 CHECK(points BETWEEN 1 AND 10000),
 recovery integer NOT NULL DEFAULT 0 CHECK(recovery BETWEEN 0 AND 100),
 revision bigint NOT NULL DEFAULT 0, updated_at timestamptz NOT NULL DEFAULT now(),updated_by uuid
);
ALTER TABLE orbit_tenant_internal.capacity_baselines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.capacity_baselines FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_capacity(p_subsidiary uuid,p_revision bigint DEFAULT NULL,p_days integer DEFAULT NULL,p_points numeric DEFAULT NULL,p_recovery integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
DECLARE a record; b orbit_tenant_internal.capacity_baselines%rowtype; writing boolean:=p_revision IS NOT NULL OR p_days IS NOT NULL OR p_points IS NOT NULL OR p_recovery IS NOT NULL;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 IF a.status='legacy' THEN RETURN public.orbit_capacity_baseline(p_revision,p_days,p_points,p_recovery); END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF writing THEN
  SELECT * INTO a FROM orbit_tenant_internal.activity_actor(p_subsidiary);
  IF a.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
  IF p_revision IS NULL OR p_days IS NULL OR p_points IS NULL OR p_recovery IS NULL OR p_days NOT BETWEEN 1 AND 365 OR p_points NOT BETWEEN 1 AND 10000 OR p_recovery NOT BETWEEN 0 AND 100 THEN RAISE EXCEPTION 'Invalid planning baseline' USING ERRCODE='22023';END IF;
  INSERT INTO orbit_tenant_internal.capacity_baselines(subsidiary_id) VALUES(p_subsidiary) ON CONFLICT DO NOTHING;
  UPDATE orbit_tenant_internal.capacity_baselines SET days=p_days,points=p_points,recovery=p_recovery,revision=revision+1,updated_by=auth.uid(),updated_at=now() WHERE subsidiary_id=p_subsidiary AND revision=p_revision RETURNING * INTO b;
  IF NOT FOUND THEN RAISE EXCEPTION 'Baseline changed; reload before saving' USING ERRCODE='40001';END IF;
 ELSE
  SELECT * INTO b FROM orbit_tenant_internal.capacity_baselines WHERE subsidiary_id=p_subsidiary;
  IF NOT FOUND THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',30,'points',20,'recovery',0,'revision',0);END IF;
 END IF;
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',b.days,'points',b.points,'recovery',b.recovery,'revision',b.revision);
END $$;
CREATE OR REPLACE FUNCTION public.orbit_shared_capacity_v3(p_subsidiary uuid,p_revision bigint DEFAULT NULL,p_days integer DEFAULT NULL,p_points numeric DEFAULT NULL,p_recovery integer DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$ SELECT orbit_tenant_internal.shared_capacity(p_subsidiary,p_revision,p_days,p_points,p_recovery) $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_capacity(uuid,bigint,integer,numeric,integer),public.orbit_shared_capacity_v3(uuid,bigint,integer,numeric,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_capacity(uuid,bigint,integer,numeric,integer),public.orbit_shared_capacity_v3(uuid,bigint,integer,numeric,integer) TO authenticated;
CREATE TABLE orbit_tenant_internal.cookie_state(
 subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id),
 activity_id text NOT NULL,member_id text NOT NULL,title text NOT NULL,quarters integer NOT NULL CHECK(quarters BETWEEN 0 AND 4),status text NOT NULL,reasons text[] NOT NULL,
 PRIMARY KEY(subsidiary_id,activity_id)
);
CREATE TABLE orbit_tenant_internal.cookie_ledger(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id),
 recorded_at timestamptz NOT NULL DEFAULT now(),member_id text NOT NULL,activity_id text,title text,event text NOT NULL,delta_quarters bigint NOT NULL,reason text NOT NULL,actor uuid,period_marker boolean NOT NULL DEFAULT false
);
CREATE INDEX cookie_ledger_scope_order ON orbit_tenant_internal.cookie_ledger(subsidiary_id,id);
ALTER TABLE orbit_tenant_internal.cookie_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE orbit_tenant_internal.cookie_ledger ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.cookie_state,orbit_tenant_internal.cookie_ledger FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.reconcile_scoped_cookies(sid uuid,payload jsonb, opening boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a jsonb; n jsonb; old orbit_tenant_internal.cookie_state%rowtype; aid text; own text; ttl text; st text; reasons text[]; units int; due date; t timestamptz:=clock_timestamp(); d date:=(t at time zone 'Asia/Kuala_Lumpur')::date; pending boolean; stalled boolean; seen_ids text[]:='{}'; evt text; 
begin
perform pg_advisory_xact_lock(hashtextextended('orbit-cookie:'||sid::text,0));
for a in select value from jsonb_array_elements(case when jsonb_typeof(payload->'activities')='array' then payload->'activities' else '[]'::jsonb end) loop
 aid:=a->>'id';own:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');ttl:=coalesce(a->>'title','Untitled');if aid is null or own is null or NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'members') x WHERE x->>'id'=own) or aid=any(seen_ids) then continue;end if;

 seen_ids:=array_append(seen_ids,aid);st:=case when a->>'status'='Cancelled' or a->>'stage'='Cancelled' then 'Cancelled' when a->>'status'='Done' or a->>'stage'='Done' then 'Done' else 'Open' end;
 reasons:='{}';pending:=false;stalled:=false;due:=orbit_internal.cookie_date(a->>'date');
 if st='Open' then
 if due<d then reasons:=array_append(reasons,'Nucleus Date missed');if d-due>=3 then reasons:=array_append(reasons,'Three or more days overdue');end if;end if;
 for n in select value from jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) loop
 if n->'accountability'='true'::jsonb and (n->>'to'=a->>'ownerId' or n->>'to'=a->>'coLeadId' or (coalesce(a->>'ownerId','')='' and n->>'to'=a->>'createdBy')) and coalesce(n->>'response','')<>'dismiss' then
 if coalesce(n->'seen','false'::jsonb)='false'::jsonb and t>=greatest(orbit_internal.cookie_time(n->>'at'),orbit_internal.cookie_time(n->>'availableAt'))+interval '24 hours' and t>=coalesce(orbit_internal.cookie_time(n->>'snoozeUntil'),'-infinity'::timestamptz) then pending:=true;end if;
 if n->>'response'='accept' and t>=orbit_internal.cookie_time(n->>'seenAt')+interval '24 hours' and (case when coalesce(a->>'progress','')~'^[0-9]+(\.[0-9]+)?$' then (a->>'progress')::numeric else 0 end)<=(case when coalesce(n->>'progressAtAcceptance','')~'^[0-9]+(\.[0-9]+)?$' then (n->>'progressAtAcceptance')::numeric else 0 end) then stalled:=true;end if;
 end if;end loop;
 if pending then reasons:=array_append(reasons,'Accountability check-in unanswered');end if;if stalled then reasons:=array_append(reasons,'Accepted check-in without recorded progress');end if;
 end if;
 units:=case when st='Cancelled' then 0 else 4-cardinality(reasons) end;
 select * into old from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=aid;
 if not found then
 if st<>'Cancelled' then
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor) values(sid,own,aid,ttl,case when opening then 'Opening balance' else 'Assigned' end,case when opening then units else 4 end,case when opening then 'Existing commitment at ledger launch; no historical events inferred' else 'Activity added' end,auth.uid());
 if not opening and units<4 then insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor) values(sid,own,aid,ttl,'Bite lost',units-4,array_to_string(reasons,'; '),auth.uid());end if;
 end if;
 elsif old.member_id<>own then
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor) values(sid,old.member_id,aid,ttl,'Transfer out',-old.quarters,'Reassigned',auth.uid()),(sid,own,aid,ttl,'Transfer in',old.quarters,'Reassigned',auth.uid());
 end if;
 if old.activity_id is not null and (old.quarters<>units or old.status<>st or old.reasons<>reasons) then
 evt:=case when st='Cancelled' then 'Cancelled' when st='Done' and old.status<>'Done' then 'Completed' when old.status='Cancelled' then 'Reopened' when units<old.quarters then 'Bite lost' when units>old.quarters then 'Recovered' else 'Condition changed' end;
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor) values(sid,own,aid,ttl,evt,units-old.quarters,coalesce(nullif(array_to_string(reasons,'; '),''),case when evt='Recovered' then 'Previous condition cleared: '||array_to_string(old.reasons,'; ') else evt end),auth.uid());
 end if;
 insert into orbit_tenant_internal.cookie_state values(sid,aid,own,ttl,units,st,reasons) on conflict(subsidiary_id,activity_id) do update set member_id=excluded.member_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from orbit_tenant_internal.cookie_state where subsidiary_id=sid and not(activity_id=any(seen_ids)) loop
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor) values(sid,old.member_id,old.activity_id,old.title,'Removed',-old.quarters,'Activity removed from workspace; history retained',auth.uid());delete from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=old.activity_id;
 end loop;
end$function$;

REVOKE ALL ON FUNCTION orbit_tenant_internal.reconcile_scoped_cookies(uuid,jsonb,boolean) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.cookie_after_snapshot() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF NEW.activated_at IS NOT NULL AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=NEW.subsidiary_id AND s.status='active') THEN
  PERFORM orbit_tenant_internal.reconcile_scoped_cookies(NEW.subsidiary_id,NEW.payload,NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_ledger l WHERE l.subsidiary_id=NEW.subsidiary_id));
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.cookie_after_snapshot() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_scoped_cookie_sync AFTER INSERT OR UPDATE OF payload ON orbit_tenant_internal.workspace_snapshots FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.cookie_after_snapshot();
CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_cookie_action(p_subsidiary uuid,p_action text,p_member text DEFAULT 'team',p_delta integer DEFAULT NULL,p_reason text DEFAULT NULL,p_reset boolean DEFAULT false,p_after bigint DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
DECLARE a record; payload jsonb; m text; bal bigint; result jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='active';
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF p_action='adjust' THEN
  SELECT * INTO a FROM orbit_tenant_internal.activity_actor(p_subsidiary);
  IF a.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 END IF;
 IF p_action NOT IN ('read','refresh','adjust') OR p_action IS NULL THEN RAISE EXCEPTION 'Unknown cookie action';END IF;
 SELECT w.payload INTO payload FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=p_subsidiary AND w.activated_at IS NOT NULL FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable';END IF;
 IF p_member IS NULL OR (p_member<>'team' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'members') x WHERE x->>'id'=p_member)) THEN RAISE EXCEPTION 'Invalid member';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('orbit-cookie:'||p_subsidiary::text,0));
 PERFORM orbit_tenant_internal.reconcile_scoped_cookies(p_subsidiary,payload,NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_ledger l WHERE l.subsidiary_id=p_subsidiary));
 IF p_action='adjust' THEN
  IF p_reset IS NULL OR length(btrim(coalesce(p_reason,''))) NOT BETWEEN 3 AND 500 OR (NOT p_reset AND (p_member='team' OR p_delta IS NULL OR p_delta=0 OR abs(p_delta::bigint)>40000)) THEN RAISE EXCEPTION 'Invalid adjustment';END IF;
  FOR m IN SELECT x->>'id' FROM jsonb_array_elements(payload->'members') x WHERE p_member='team' OR x->>'id'=p_member LOOP
   SELECT coalesce(sum(l.delta_quarters),0) INTO bal FROM orbit_tenant_internal.cookie_ledger l WHERE l.subsidiary_id=p_subsidiary AND l.member_id=m;
   INSERT INTO orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,event,delta_quarters,reason,actor,period_marker) VALUES(p_subsidiary,m,CASE WHEN p_reset THEN 'Period reset' ELSE 'Adjustment' END,CASE WHEN p_reset THEN -bal ELSE p_delta END,btrim(p_reason),auth.uid(),p_reset);
  END LOOP;
 END IF;
 IF p_action='read' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id),'[]') INTO result FROM (SELECT l.id,l.recorded_at,l.member_id,l.activity_id,l.title,l.event,l.delta_quarters,l.reason,l.period_marker FROM orbit_tenant_internal.cookie_ledger l WHERE l.subsidiary_id=p_subsidiary AND (p_member='team' OR l.member_id=p_member) AND l.id>coalesce(p_after,0) ORDER BY l.id LIMIT 500) t;
  RETURN result;
 END IF;
 RETURN jsonb_build_object('ok',true,'subsidiary_id',p_subsidiary);
END $$;
CREATE OR REPLACE FUNCTION public.orbit_scoped_cookie_v3(p_subsidiary uuid,p_action text,p_member text DEFAULT 'team',p_delta integer DEFAULT NULL,p_reason text DEFAULT NULL,p_reset boolean DEFAULT false,p_after bigint DEFAULT 0)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$ SELECT orbit_tenant_internal.scoped_cookie_action(p_subsidiary,p_action,p_member,p_delta,p_reason,p_reset,p_after) $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.scoped_cookie_action(uuid,text,text,integer,text,boolean,bigint),public.orbit_scoped_cookie_v3(uuid,text,text,integer,text,boolean,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.scoped_cookie_action(uuid,text,text,integer,text,boolean,bigint),public.orbit_scoped_cookie_v3(uuid,text,text,integer,text,boolean,bigint) TO authenticated;
