-- Staged unified service. Apply only with legacy client cutover and regression tests.
BEGIN;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_intray(p_subsidiary uuid, p_action text, p_id uuid DEFAULT NULL::uuid, p_version bigint DEFAULT NULL::bigint, p_revision bigint DEFAULT NULL::bigint, p_fields jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record;actor record;w record;t orbit_tenant_internal.intray_requests%rowtype; mid text; lead text; co text; customer text;project text;start_on date;due_on date;title text;description text;notes text;act jsonb;newp jsonb;nextrev bigint;rows jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status IN ('active','legacy');
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id),'[]') INTO rows FROM (SELECT q.id,q.title,q.description,q.start_date,q.due_date,q.status,q.activity_id,q.created_at,q.updated_at,q.version,q.retirement_reason FROM orbit_tenant_internal.intray_requests q WHERE q.subsidiary_id=p_subsidiary ORDER BY q.created_at DESC,q.id LIMIT 1001) r;
  IF jsonb_array_length(rows)>1000 THEN RAISE EXCEPTION 'In-tray exceeds display limit; contact administrator';END IF;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'records',rows,'can_drop',a.persona='admin' AND a.executive_role IN ('ceo','coo'),'can_route',a.persona='admin');
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('drop','route','retire') OR p_id IS NULL OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid In-tray command' USING ERRCODE='22023';END IF;
 IF a.status='legacy' THEN
 SELECT x.role AS persona,x.member_slot,x.email INTO STRICT actor FROM public.orbit_allowed_emails x JOIN auth.users u ON u.id=auth.uid() AND lower(u.email)=x.email WHERE x.email=lower(auth.jwt()->>'email') AND x.is_active AND x.member_slot IS NOT NULL FOR SHARE OF x;
 ELSE
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 END IF;
 IF actor.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 -- Lock the same snapshot before request rows for every mutation, including executive drops.
 IF a.status='legacy' THEN
 SELECT payload,revision INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE;
 ELSE
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501';END IF;
 IF p_action='drop' THEN
  IF (a.status='legacy' AND NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails x WHERE x.email=actor.email AND x.is_active AND x.role='admin' AND x.executive_role IN ('ceo','coo'))) OR (a.status='active' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email') AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo'))) THEN RAISE EXCEPTION 'Executive appointment required' USING ERRCODE='42501';END IF;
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
   IF a.status='legacy' THEN
    IF NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=lead FOR SHARE OF m) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=co FOR SHARE OF m)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   ELSE
   IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=lead FOR SHARE OF m,i) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=co FOR SHARE OF m,i)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   END IF;
   IF customer<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'customers') x WHERE x->>'id'=customer) THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501';END IF;
   IF project<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(w.payload->'projects','[]')) x WHERE x->>'id'=project AND x->>'status' NOT IN ('Archived','Done','Cancelled')) THEN RAISE EXCEPTION 'Project unavailable' USING ERRCODE='42501';END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'='tray_'||p_id::text OR x->>'sourceIntrayId'=p_id::text) THEN RAISE EXCEPTION 'Request already linked; review existing activity' USING ERRCODE='40001';END IF;
   act:=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'createdBy',mid,'assignedBy',mid,'ownerId',lead,'coLeadId',co,'type','To-do','date',due_on::text,'startDate',start_on::text,'time','','status','Planned','stage','To do','priority','Normal','notes',concat_ws(chr(10),nullif(t.description,''),nullif(notes,'')),'customerId',customer,'projectId',project,'createdAt',now(),'storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','checklist','[]'::jsonb);
   newp:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(act));
   IF pg_column_size(newp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
   IF a.status='legacy' THEN
    UPDATE public.orbit_workspace SET payload=newp,revision=revision+1,updated_at=now(),updated_by=auth.uid() WHERE id='main' RETURNING revision INTO nextrev;
   ELSE
    UPDATE orbit_tenant_internal.workspace_snapshots SET payload=newp,revision=revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO nextrev;
   END IF;
   UPDATE orbit_tenant_internal.intray_requests SET status='Organised',activity_id=act->>'id',version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  END IF;
 END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'intray_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'version',t.version));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'activity_id',t.activity_id,'version',t.version,'revision',coalesce(nextrev,w.revision));
END $function$
;
COMMIT;
