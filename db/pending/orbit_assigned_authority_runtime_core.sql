-- STAGED candidate endpoint refactors; not a complete cutover.
-- Requires assigned authority foundation, UI changes, guard/raw-write audit and full regression.
-- Never apply alone. Legacy shared-write trigger and administration still require conversion.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_nudge(p_subsidiary uuid, p_activity text, p_action text, p_mode text DEFAULT 'standard'::text, p_message text DEFAULT NULL::text, p_event text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; mid text; exec_role text; a jsonb; pos bigint; recipient text; pending boolean; recent boolean; events jsonb; event jsonb; n bigint;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 mid:='m'||actor.member_slot;
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 SELECT x,ord INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_activity;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 events:=coalesce(a->'nudges','[]');
 IF p_action='send' THEN
 IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,'executive_nudge') OR (p_mode IN ('ceo_override','override') AND NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,'nudge_override')) THEN RAISE EXCEPTION 'Assigned Nudge authority required' USING ERRCODE='42501';END IF;
 IF p_mode IS NULL OR p_mode NOT IN ('standard','custom','ceo_override','override') OR p_message IS NULL OR length(btrim(p_message)) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Invalid Nudge' USING ERRCODE='22023';END IF;
 IF coalesce(a->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(a->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity closed' USING ERRCODE='42501';END IF;
 recipient:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=recipient FOR SHARE OF m,i) THEN RAISE EXCEPTION 'No active accountable person' USING ERRCODE='42501';END IF;
 SELECT coalesce(bool_or(coalesce(x->>'seen','false')='false'),false),coalesce(bool_or((x->>'at')::timestamptz>now()-interval '24 hours'),false) INTO pending,recent FROM jsonb_array_elements(events) x WHERE x->>'to'=recipient;
 IF p_mode='standard' AND (pending OR recent) THEN RAISE EXCEPTION 'A Nudge is pending or sent in the last 24 hours' USING ERRCODE='P0001';END IF;
 event:=jsonb_build_object('id',gen_random_uuid(),'to',recipient,'from',mid,'at',now(),'availableAt',now(),'seen',false,'kind','Focus','reason',btrim(p_message),'source','ORBIT','sendMode',p_mode);
 events:=events||jsonb_build_array(event);
 ELSIF p_action='ack' THEN
 SELECT x INTO event FROM jsonb_array_elements(events) x WHERE x->>'id'=p_event;
 IF event IS NULL OR event->>'to' IS DISTINCT FROM mid OR event->>'seen'='true' THEN RAISE EXCEPTION 'ORBIT_NUDGE_ACK_DENIED' USING ERRCODE='42501';END IF;
 SELECT jsonb_agg(CASE WHEN x->>'id'=p_event THEN x||jsonb_build_object('seen',true,'ackAt',now()) ELSE x END ORDER BY ord) INTO events FROM jsonb_array_elements(events) WITH ORDINALITY t(x,ord);
 ELSE RAISE EXCEPTION 'Unknown Nudge action' USING ERRCODE='22023';END IF;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(w.payload,ARRAY['activities',(pos-1)::text,'nudges'],events,true),revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO n;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'nudge_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'nudge_id',event->>'id','revision',n));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'revision',n,'id',event->>'id','pending',pending,'recent',recent);
END $function$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_intray(p_subsidiary uuid, p_action text, p_id uuid DEFAULT NULL::uuid, p_version bigint DEFAULT NULL::bigint, p_revision bigint DEFAULT NULL::bigint, p_fields jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record;actor record;w record;t orbit_tenant_internal.intray_requests%rowtype; mid text; lead text; co text; customer text;project text;start_on date;due_on date;title text;description text;notes text;act jsonb;newp jsonb;nextrev bigint;rows jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='active';
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id),'[]') INTO rows FROM (SELECT q.id,q.title,q.description,q.start_date,q.due_date,q.status,q.activity_id,q.created_at,q.updated_at,q.version,q.retirement_reason FROM orbit_tenant_internal.intray_requests q WHERE q.subsidiary_id=p_subsidiary ORDER BY q.created_at DESC,q.id LIMIT 1001) r;
  IF jsonb_array_length(rows)>1000 THEN RAISE EXCEPTION 'In-tray exceeds display limit; contact administrator';END IF;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'records',rows,'can_drop',orbit_tenant_internal.has_assigned_authority(p_subsidiary,'intray_submit'),'can_route',a.persona='admin');
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('drop','route','retire') OR p_id IS NULL OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid In-tray command' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 IF p_action IN ('route','retire') AND actor.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 -- Lock the same snapshot before request rows for every mutation, including executive drops.
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501';END IF;
 IF p_action='drop' THEN
  IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,'intray_submit') THEN RAISE EXCEPTION 'Assigned In-tray authority required' USING ERRCODE='42501';END IF;
  title:=btrim(p_fields->>'title');description:=coalesce(p_fields->>'description','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;
  IF title IS NULL OR length(title) NOT BETWEEN 1 AND 200 OR length(description)>10000 OR (start_on IS NOT NULL AND due_on IS NOT NULL AND start_on>due_on) THEN RAISE EXCEPTION 'Invalid request' USING ERRCODE='22023';END IF;
  INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,start_date,due_date,created_by) VALUES(p_subsidiary,p_id,title,description,start_on,due_on,auth.uid()) ON CONFLICT(subsidiary_id,id) DO NOTHING;
  SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
  IF t.created_by IS DISTINCT FROM auth.uid() OR t.title IS DISTINCT FROM title OR t.description IS DISTINCT FROM description OR t.start_date IS DISTINCT FROM start_on OR t.due_date IS DISTINCT FROM due_on THEN RAISE EXCEPTION 'Request identifier already used' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501';END IF;
  IF p_version IS DISTINCT FROM t.version OR p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Request or workspace changed; reload' USING ERRCODE='40001';END IF;
  IF t.status<>'In-tray' THEN RAISE EXCEPTION 'Request already organised or retired' USING ERRCODE='22023';END IF;
  IF p_action='retire' THEN
   notes:=btrim(p_fields->>'reason');
   IF notes IS NULL OR length(notes) NOT BETWEEN 20 AND 2000 THEN RAISE EXCEPTION 'Retirement reason required (20–2000 characters)' USING ERRCODE='22023';END IF;
   UPDATE orbit_tenant_internal.intray_requests SET status='Retired',retirement_reason=notes,retired_by=auth.uid(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  ELSE
   lead:=p_fields->>'lead';co:=coalesce(p_fields->>'co_lead','');customer:=coalesce(p_fields->>'customer','');project:=coalesce(p_fields->>'project','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;notes:=coalesce(p_fields->>'notes','');
   IF lead IS NULL OR lead=co OR start_on IS NULL OR due_on IS NULL OR start_on>due_on OR length(notes)>10000 THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
   IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=lead FOR SHARE OF m,i) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=co FOR SHARE OF m,i)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   IF customer<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'customers') x WHERE x->>'id'=customer) THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501';END IF;
   IF project<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(w.payload->'projects','[]')) x WHERE x->>'id'=project AND x->>'status' NOT IN ('Archived','Done','Cancelled')) THEN RAISE EXCEPTION 'Project unavailable' USING ERRCODE='42501';END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'='tray_'||p_id::text OR x->>'sourceIntrayId'=p_id::text) THEN RAISE EXCEPTION 'Request already linked; review existing activity' USING ERRCODE='40001';END IF;
   act:=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'createdBy',mid,'assignedBy',mid,'ownerId',lead,'coLeadId',co,'type','To-do','date',due_on::text,'startDate',start_on::text,'time','','status','Planned','stage','To do','priority','Normal','notes',concat_ws(chr(10),nullif(t.description,''),nullif(notes,'')),'customerId',customer,'projectId',project,'createdAt',now(),'storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','checklist','[]'::jsonb);
   newp:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(act));
   IF pg_column_size(newp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
   UPDATE orbit_tenant_internal.workspace_snapshots SET payload=newp,revision=revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO nextrev;
   UPDATE orbit_tenant_internal.intray_requests SET status='Organised',activity_id=act->>'id',version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  END IF;
 END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'intray_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'version',t.version));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'activity_id',t.activity_id,'version',t.version,'revision',coalesce(nextrev,w.revision));
END $function$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.group_overview()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 WITH metrics AS (
 SELECT a.subsidiary_id,a.name,a.executive_role,a.status,count(r.body) AS activities,
 count(r.body) FILTER(WHERE NOT(coalesce(btrim(r.body->>'status'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(btrim(r.body->>'stage'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$')) AS open_activities
 FROM orbit_tenant_internal.authorized_workspaces() a JOIN orbit_tenant_internal.current_record_sets s ON s.subsidiary_id=a.subsidiary_id
 LEFT JOIN orbit_tenant_internal.operational_records r ON r.subsidiary_id=a.subsidiary_id AND r.collection='activities'
 WHERE orbit_tenant_internal.has_assigned_authority(a.subsidiary_id,'foreward')
 GROUP BY a.subsidiary_id,a.name,a.executive_role,a.status
 )
 SELECT jsonb_build_object('group','PipoNex Group','subsidiaries',coalesce(jsonb_agg(to_jsonb(m) ORDER BY m.name),'[]'::jsonb),'total_activities',coalesce(sum(m.activities),0),'open_activities',coalesce(sum(m.open_activities),0)) FROM metrics m
$function$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.foreward_open_activities(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE a record; result jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary AND w.status='active' AND orbit_tenant_internal.has_assigned_authority(p_subsidiary,'foreward');
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=p_subsidiary) THEN RAISE EXCEPTION 'ORBIT_EXECUTIVE_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',r.record_id,'title',r.body->>'title','date',r.body->>'date','status',r.body->>'status','owner',coalesce(m.body->>'name',r.body->>'ownerId'),'pending',EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(r.body->'nudges','[]')) n WHERE n->>'to'=coalesce(nullif(r.body->>'ownerId',''),r.body->>'createdBy') AND coalesce(n->>'seen','false')='false')) ORDER BY r.ordinal),'[]') INTO result
 FROM orbit_tenant_internal.operational_records r LEFT JOIN orbit_tenant_internal.operational_records m ON m.subsidiary_id=r.subsidiary_id AND m.collection='members' AND m.record_id=coalesce(nullif(r.body->>'ownerId',''),r.body->>'createdBy')
 WHERE r.subsidiary_id=p_subsidiary AND r.collection='activities' AND coalesce(r.body->>'status','')!~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND coalesce(r.body->>'stage','')!~* '^(done|completed?|closed|cancelled|canceled|archived)$';
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'name',a.name,'executive_role',a.executive_role,'activities',result);
END $function$;

CREATE OR REPLACE FUNCTION public.orbit_executive_nudge(p_activity text, p_kind text, p_message text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot into slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and orbit_tenant_internal.has_assigned_authority((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy'),'executive_nudge');
if auth.uid() is null or slot is null then raise exception 'Assigned Nudge authority required' using errcode='42501'; end if;
if p_kind is null or p_kind not in ('Update','Verify','Focus') or length(btrim(coalesce(p_message,''))) not between 1 and 2000 then raise exception 'Invalid nudge'; end if;
select * into w from public.orbit_workspace where id='main' for update;
select v,ord-1 into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as x(v,ord) where v->>'id'=p_activity;
if a is null then raise exception 'Activity unavailable'; end if;
if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is closed; use formal verification instead'; end if;
recipient=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
if not exists(select 1 from public.orbit_allowed_emails where 'm'||member_slot=recipient and is_active) then raise exception 'No active accountable person'; end if;
if exists(select 1 from jsonb_array_elements(coalesce(a->'nudges','[]'::jsonb)) v where v->>'to'=recipient and (coalesce(v->>'seen','false')='false' or (v->>'at')::timestamptz>stamp-interval '24 hours')) then raise exception 'A nudge is pending or was sent within 24 hours'; end if;
nid=gen_random_uuid()::text;
n=jsonb_build_object('id',nid,'to',recipient,'from','m'||slot,'at',stamp,'availableAt',stamp,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source','FOREWARD');
perform public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'nudges'],coalesce(a->'nudges','[]'::jsonb)||jsonb_build_array(n)));
return nid;
end;$function$;

CREATE OR REPLACE FUNCTION public.orbit_executive_nudge_v2(p_activity text, p_kind text, p_message text, p_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; pending boolean; recent boolean; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot into slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and orbit_tenant_internal.has_assigned_authority((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy'),'executive_nudge');
if auth.uid() is null or slot is null then raise exception 'Assigned Nudge authority required' using errcode='42501'; end if;
if p_kind is null or p_kind not in ('Update','Verify','Focus') or length(btrim(coalesce(p_message,''))) not between 1 and 2000 then raise exception 'Invalid nudge'; end if;
if p_mode is null or p_mode not in ('standard','custom','ceo_override','override') then raise exception 'Invalid nudge mode'; end if;
if p_mode <> 'standard' and p_kind <> 'Focus' then raise exception 'Override applies only to Nudges'; end if;
if p_mode IN ('ceo_override','override') and NOT orbit_tenant_internal.has_assigned_authority((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy'),'nudge_override') then raise exception 'Assigned Nudge Override authority required' using errcode='42501'; end if;
select * into w from public.orbit_workspace where id='main' for update;
select v,ord-1 into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as x(v,ord) where v->>'id'=p_activity;
if a is null then raise exception 'Activity unavailable'; end if;
if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is closed; use formal verification instead'; end if;
recipient=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
if not exists(select 1 from public.orbit_allowed_emails where 'm'||member_slot=recipient and is_active) then raise exception 'No active accountable person'; end if;
select coalesce(bool_or(coalesce(v->>'seen','false')='false'),false), coalesce(bool_or((v->>'at')::timestamptz>stamp-interval '24 hours'),false) into pending,recent from jsonb_array_elements(coalesce(a->'nudges','[]'::jsonb)) v where v->>'to'=recipient;
if p_mode='standard' and (pending or recent) then raise exception 'A nudge is pending or was sent within 24 hours'; end if;
nid=gen_random_uuid()::text;
n=jsonb_build_object('id',nid,'to',recipient,'from','m'||slot,'at',stamp,'availableAt',stamp,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source','FOREWARD','sendMode',p_mode);
perform public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'nudges'],coalesce(a->'nudges','[]'::jsonb)||jsonb_build_array(n)));
return jsonb_build_object('id',nid,'pending',pending,'recent',recent);
end;$function$;

-- Legacy In-tray direct INSERT must use assigned authority, not administrator persona.
-- Narrow boolean helper for RLS; no caller-supplied identity or subsidiary.
CREATE FUNCTION orbit_tenant_internal.can_submit_legacy_intray()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT orbit_tenant_internal.has_assigned_authority(
 (SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy'), 'intray_submit');
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.can_submit_legacy_intray() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.can_submit_legacy_intray() TO authenticated;
DROP POLICY orbit_intray_insert_admin ON public.orbit_intray;
CREATE POLICY orbit_intray_insert_assigned ON public.orbit_intray FOR INSERT TO authenticated
 WITH CHECK (created_by=(SELECT auth.uid()) AND (SELECT orbit_tenant_internal.can_submit_legacy_intray()));

-- Preserve read-only observer boundary in generic legacy workspace RPC.
CREATE OR REPLACE FUNCTION public.orbit_write_workspace(p_expected_revision bigint, p_payload jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE new_revision bigint;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role<>'observer'
 ) THEN
   RAISE EXCEPTION 'ORBIT_ACCESS_DENIED' USING errcode='42501';
 END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
   RAISE EXCEPTION 'Orbit payload must be an object';
 END IF;
 IF pg_column_size(p_payload)>3000000 THEN
   RAISE EXCEPTION 'Orbit payload exceeds 3 MB; export an archive';
 END IF;
 UPDATE public.orbit_workspace
 SET payload=p_payload, revision=revision+1, updated_at=now(),updated_by=auth.uid()
 WHERE id='main' AND revision=p_expected_revision RETURNING revision INTO new_revision;
 IF new_revision IS NULL THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING errcode='40001'; END IF;
 RETURN new_revision;
END $function$
;
