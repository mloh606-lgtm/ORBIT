-- Expand the existing NexPipo roster without altering any current records or privileges.
-- Validate replacement constraints before removing the fixed-slot checks.
ALTER TABLE public.orbit_allowed_emails ADD CONSTRAINT orbit_allowed_emails_member_slot_positive CHECK (member_slot > 0);
ALTER TABLE public.orbit_intray ADD CONSTRAINT orbit_intray_assigned_slot_positive CHECK (assigned_slot > 0);
ALTER TABLE public.orbit_allowed_emails DROP CONSTRAINT orbit_allowed_emails_member_slot_check;
ALTER TABLE public.orbit_intray DROP CONSTRAINT orbit_intray_assigned_slot_check;
CREATE OR REPLACE FUNCTION orbit_private.validate_workspace_payload(p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare k text; v jsonb;
begin
 if jsonb_typeof(p) is distinct from 'object' then raise exception 'Invalid workspace object'; end if;
 if pg_column_size(p)>3000000 then raise exception 'Workspace exceeds 3 MB'; end if;
 foreach k in array array['members','customers','activities','notes','sprints'] loop
   if k='sprints' and not (p ? k) then continue; end if;
   if jsonb_typeof(p->k) is distinct from 'array' then raise exception 'Invalid workspace collection: %',k; end if;
   if exists(select 1 from jsonb_array_elements(p->k) a where jsonb_typeof(a) is distinct from 'object') then raise exception 'Invalid record in %',k; end if;
   if k in ('members','customers','activities') then
     if exists(select 1 from jsonb_array_elements(p->k) a where jsonb_typeof(a->'id') is distinct from 'string' or btrim(coalesce(a->>'id',''))='') then raise exception 'Missing record ID in %',k; end if;
     if exists(select 1 from jsonb_array_elements(p->k) a group by a->>'id' having count(*)>1) then raise exception 'Duplicate record ID in %',k; end if;
   end if;
 end loop;
 if jsonb_array_length(p->'members') NOT BETWEEN 1 AND 32767 or exists(select 1 from jsonb_array_elements(p->'members') m where m->>'id' !~ '^m[1-9][0-9]{0,4}$' or (substring(m->>'id' from 2))::integer > 32767) then raise exception 'Invalid member roster'; end if;
 for v in select value from jsonb_array_elements(p->'activities') loop
   if coalesce(v->>'date','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Invalid activity date'; end if;
   perform (v->>'date')::date;
 end loop;
 if exists(select 1 from jsonb_array_elements(p->'activities') a where coalesce(a->>'sourceIntrayId','')<>'' group by a->>'sourceIntrayId' having count(*)>1) then raise exception 'Duplicate In-tray linkage'; end if;
 if exists(select 1 from jsonb_array_elements(p->'activities') a where coalesce(a->>'customerId','')<>'' and not exists(select 1 from jsonb_array_elements(p->'customers') c where c->>'id'=a->>'customerId')) then raise exception 'Invalid activity customer reference'; end if;
end;
$function$;

CREATE OR REPLACE FUNCTION orbit_internal.cookie_reconcile(payload jsonb, opening boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a jsonb; n jsonb; old public.orbit_cookie_state%rowtype; aid text; own text; ttl text; st text; reasons text[]; units int; due date; t timestamptz:=clock_timestamp(); d date:=(t at time zone 'Asia/Kuala_Lumpur')::date; pending boolean; stalled boolean; seen_ids text[]:='{}'; evt text; 
begin
perform pg_advisory_xact_lock(2601212);
for a in select value from jsonb_array_elements(case when jsonb_typeof(payload->'activities')='array' then payload->'activities' else '[]'::jsonb end) loop
 aid:=a->>'id';own:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');ttl:=coalesce(a->>'title','Untitled');if aid is null or own is null or NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'members') x WHERE x->>'id'=own) or aid=any(seen_ids) then continue;end if;
 if exists(select 1 from orbit_private.recovery_receipts h where h.action='replacement' and h.evidence->>'activity_id'=aid) then continue; end if;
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
 select * into old from public.orbit_cookie_state where activity_id=aid;
 if not found then
 if st<>'Cancelled' then
 insert into public.orbit_cookie_ledger(member_id,activity_id,title,event,delta_quarters,reason,actor) values(own,aid,ttl,case when opening then 'Opening balance' else 'Assigned' end,case when opening then units else 4 end,case when opening then 'Existing commitment at ledger launch; no historical events inferred' else 'Activity added' end,auth.uid());
 if not opening and units<4 then insert into public.orbit_cookie_ledger(member_id,activity_id,title,event,delta_quarters,reason,actor) values(own,aid,ttl,'Bite lost',units-4,array_to_string(reasons,'; '),auth.uid());end if;
 end if;
 elsif old.member_id<>own then
 insert into public.orbit_cookie_ledger(member_id,activity_id,title,event,delta_quarters,reason,actor) values(old.member_id,aid,ttl,'Transfer out',-old.quarters,'Reassigned',auth.uid()),(own,aid,ttl,'Transfer in',old.quarters,'Reassigned',auth.uid());
 end if;
 if old.activity_id is not null and (old.quarters<>units or old.status<>st or old.reasons<>reasons) then
 evt:=case when st='Cancelled' then 'Cancelled' when st='Done' and old.status<>'Done' then 'Completed' when old.status='Cancelled' then 'Reopened' when units<old.quarters then 'Bite lost' when units>old.quarters then 'Recovered' else 'Condition changed' end;
 insert into public.orbit_cookie_ledger(member_id,activity_id,title,event,delta_quarters,reason,actor) values(own,aid,ttl,evt,units-old.quarters,coalesce(nullif(array_to_string(reasons,'; '),''),case when evt='Recovered' then 'Previous condition cleared: '||array_to_string(old.reasons,'; ') else evt end),auth.uid());
 end if;
 insert into public.orbit_cookie_state values(aid,own,ttl,units,st,reasons) on conflict(activity_id) do update set member_id=excluded.member_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from public.orbit_cookie_state where not(activity_id=any(seen_ids)) loop
 insert into public.orbit_cookie_ledger(member_id,activity_id,title,event,delta_quarters,reason,actor) values(old.member_id,old.activity_id,old.title,'Removed',-old.quarters,'Activity removed from workspace; history retained',auth.uid());delete from public.orbit_cookie_state where activity_id=old.activity_id;
 end loop;
end$function$;

CREATE OR REPLACE FUNCTION public.orbit_cookie_adjust(p_member text, p_delta integer, p_reason text, p_reset boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$declare m text; b bigint;begin
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'Administrator required';end if;
 if p_member is null or (p_member<>'team' and NOT EXISTS(SELECT 1 FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'members') x WHERE w.id='main' AND x->>'id'=p_member)) or length(trim(coalesce(p_reason,'')))<3 or length(p_reason)>500 then raise exception 'Choose a valid member and reason';end if;
 if not p_reset and (p_delta is null or p_delta=0 or abs(p_delta::bigint)>40000 or p_member='team') then raise exception 'Adjustment requires a member and nonzero amount';end if;
 perform pg_advisory_xact_lock(2601212);
 for m in select x->>'id' from public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'members') x where w.id='main' AND (p_member='team' OR x->>'id'=p_member) loop
 select coalesce(sum(delta_quarters),0) into b from public.orbit_cookie_ledger where member_id=m;
 insert into public.orbit_cookie_ledger(member_id,event,delta_quarters,reason,actor,period_marker) values(m,case when p_reset then 'Period reset' else 'Adjustment' end,case when p_reset then -b else p_delta end,trim(p_reason),auth.uid(),p_reset);
 end loop;end$function$;

CREATE OR REPLACE FUNCTION public.orbit_reconcile_request(p_id uuid, p_action text, p_reason text, p_expected_revision bigint, p_expected_updated_at timestamp with time zone)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; next_t public.orbit_intray%rowtype; n bigint; a jsonb; lead_slot integer;
begin
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
 if length(btrim(coalesce(p_reason,''))) not between 5 and 1000 then raise exception 'Enter a reason of 5 to 1000 characters'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected_revision then raise exception 'Workspace changed; refresh health check'; end if;
 select * into t from public.orbit_intray where id=p_id for update;
 if not found or t.updated_at is distinct from p_expected_updated_at then raise exception 'Request changed; refresh health check'; end if;
 select count(*) into n from jsonb_array_elements(w.payload->'activities') v where v->>'sourceIntrayId'=p_id::text or v->>'id'='tray_'||p_id::text;
 if p_action='complete_routing' then
 if t.status<>'In-tray' or n<>1 then raise exception 'Request is not eligible for completion'; end if;
 select v into a from jsonb_array_elements(w.payload->'activities') v where v->>'sourceIntrayId'=p_id::text or v->>'id'='tray_'||p_id::text;
 if coalesce(a->>'ownerId','') !~ '^m[1-9][0-9]{0,4}$' then raise exception 'Linked activity has no valid lead'; end if;
 lead_slot=substring(a->>'ownerId' from 2)::integer;
 if not exists(select 1 from public.orbit_allowed_emails where member_slot=lead_slot and is_active) then raise exception 'Linked activity lead is inactive'; end if;
 update public.orbit_intray set status='Organised',category='General work',assigned_slot=lead_slot,organised_at=now(),updated_at=now() where id=p_id returning * into next_t;
 elsif p_action='reopen_request' then
 if t.status<>'Organised' or n<>0 then raise exception 'Request is not eligible for reopening'; end if;
 update public.orbit_intray set status='In-tray',category='Uncategorised',assigned_slot=null,organised_at=null,updated_at=now() where id=p_id returning * into next_t;
 else raise exception 'Unknown reconciliation action';
 end if;
 insert into orbit_private.reconciliation_log(request_id,action,reason,actor,before_state,after_state) values(p_id,p_action,btrim(p_reason),auth.uid(),to_jsonb(t),to_jsonb(next_t));
 return 'Reconciliation recorded';
end;
$function$;
CREATE OR REPLACE FUNCTION public.orbit_manage_member(p_email text, p_member_slot smallint, p_role text, p_display_name text, p_is_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE normalized_email text; caller_email text; target public.orbit_allowed_emails%rowtype; caller_is_ceo boolean; w public.orbit_workspace%rowtype; mid text; colour text;
BEGIN
 lock table public.orbit_allowed_emails in share row exclusive mode;
 caller_email:=lower(auth.jwt()->>'email');
 IF auth.uid() IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=caller_email AND a.is_active AND a.role='admin'
 ) THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING errcode='42501'; END IF;
 normalized_email:=lower(btrim(coalesce(p_email,'')));
 IF length(normalized_email)>254 OR normalized_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
   RAISE EXCEPTION 'Enter a valid email address';
 END IF;
 IF p_member_slot IS NULL OR p_member_slot < 1 THEN
   RAISE EXCEPTION 'Member slot must be positive';
 END IF;
 IF p_role IS NULL OR p_role NOT IN ('admin','member','observer','lead','pm') THEN
   RAISE EXCEPTION 'Select a valid persona';
 END IF;
 IF p_is_active IS NULL THEN RAISE EXCEPTION 'Member status is required'; END IF;
 IF length(btrim(coalesce(p_display_name,''))) NOT BETWEEN 1 AND 80 THEN
   RAISE EXCEPTION 'Name must have 1 to 80 characters';
 END IF;
 IF normalized_email=caller_email AND (p_role<>'admin' OR NOT p_is_active) THEN
   RAISE EXCEPTION 'You cannot revoke your own administrator access';
 END IF;
 SELECT * INTO target FROM public.orbit_allowed_emails a WHERE a.email=normalized_email;
 SELECT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=caller_email AND a.is_active AND a.role='admin' AND a.executive_role='ceo') INTO caller_is_ceo;
 IF target.executive_role IN ('ceo','coo') AND NOT caller_is_ceo
    AND (target.email IS DISTINCT FROM caller_email OR target.member_slot IS DISTINCT FROM p_member_slot OR target.role IS DISTINCT FROM p_role OR target.is_active IS DISTINCT FROM p_is_active) THEN
   RAISE EXCEPTION 'Only the CEO may change executive accounts' USING errcode='42501';
 END IF;
 IF EXISTS(
   SELECT 1 FROM public.orbit_allowed_emails a
   WHERE a.member_slot=p_member_slot AND a.email<>normalized_email
 ) THEN RAISE EXCEPTION 'That colour slot is already occupied'; END IF;
 INSERT INTO public.orbit_allowed_emails AS a(email,member_slot,role,display_name,is_active)
 VALUES(normalized_email,p_member_slot,p_role,btrim(p_display_name),p_is_active)
 ON CONFLICT(email) DO UPDATE
 SET member_slot=excluded.member_slot,role=excluded.role,
     display_name=excluded.display_name,is_active=excluded.is_active;
 -- Provision the corresponding durable member record before allowing the slot to sign in.
 SELECT * INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable'; END IF;
 mid:='m'||p_member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN
   colour:=(ARRAY['#7762D9','#E8954F','#26A99B','#DE6C95','#4E8DD7','#997257','#527B72','#8D6EA0'])[(p_member_slot-1)%8+1];
   PERFORM public.orbit_write_workspace(w.revision,jsonb_set(w.payload,'{members}',w.payload->'members'||jsonb_build_array(jsonb_build_object('id',mid,'name',btrim(p_display_name),'color',colour))));
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.orbit_allowed_emails WHERE role='admin' AND is_active) THEN
   RAISE EXCEPTION 'At least one active administrator is required';
 END IF;
END $function$;

-- Reject stale clients which would truncate member history after an expanded roster.
CREATE OR REPLACE FUNCTION orbit_private.guard_workspace() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $function$
BEGIN
 PERFORM orbit_private.validate_workspace_payload(NEW.payload);
 IF TG_OP='UPDATE' THEN
  IF NEW.revision<>OLD.revision+1 THEN RAISE EXCEPTION 'Invalid workspace revision'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(OLD.payload->'members') m WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(NEW.payload->'members') n WHERE n->>'id'=m->>'id')) THEN RAISE EXCEPTION 'Existing member records must be preserved'; END IF;
 END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.orbit_recovery_manage(p_action text DEFAULT 'list'::text, p_count integer DEFAULT NULL::integer, p_days integer DEFAULT NULL::integer, p_revision bigint DEFAULT NULL::bigint, p_expected bigint DEFAULT NULL::bigint, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; target jsonb; n bigint; result jsonb; cutoff bigint;
begin
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
 if p_action='settings' then
 if p_count is null or p_days is null or p_count not in (10,25,50,100) or p_days not in (7,30,90) then raise exception 'Invalid retention limits'; end if;
 update orbit_private.recovery_settings set max_revisions=p_count,max_days=p_days,updated_at=now(),updated_by=auth.uid() where id=true;
 insert into orbit_private.security_events(actor_id,event_type,subject_key,after_state) values(auth.uid(),'recovery.settings','main',jsonb_build_object('max_revisions',p_count,'max_days',p_days));
 elsif p_action='export' then
 insert into orbit_private.security_events(actor_id,event_type,subject_key) values(auth.uid(),'recovery.export','main');
 return jsonb_build_object('format','ORBIT recovery history v1','exported_at',now(),'snapshots',coalesce((select jsonb_agg(to_jsonb(h) order by revision desc) from orbit_private.workspace_history h where workspace_id='main'),'[]'::jsonb));
 elsif p_action in ('prune','clear') then
 if p_confirm is distinct from 'DELETE HISTORY' then raise exception 'Confirmation required'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected then raise exception 'Workspace changed; refresh and export again'; end if;
 if p_action='prune' then n=orbit_private.prune_history(); else delete from orbit_private.workspace_history where workspace_id='main' and not protected; get diagnostics n=row_count; end if;
 insert into orbit_private.security_events(actor_id,event_type,subject_key,after_state) values(auth.uid(),'recovery.'||p_action,'main',jsonb_build_object('deleted',n,'revision',p_expected));
 return jsonb_build_object('deleted',n);
 elsif p_action='checkpoint' then
 if p_confirm is distinct from 'PROTECT CURRENT' then raise exception 'Confirmation required'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected then raise exception 'Workspace changed; refresh before protecting'; end if;
 if not exists(select 1 from orbit_private.workspace_history where workspace_id='main' and revision=w.revision and protected) and (select count(*) from orbit_private.workspace_history where workspace_id='main' and protected)>=3 then raise exception 'Protected checkpoint limit reached'; end if;
 insert into orbit_private.workspace_history(workspace_id,revision,payload,actor,protected) values(w.id,w.revision,w.payload,w.updated_by,true) on conflict(workspace_id,revision) do update set protected=true;
 insert into orbit_private.security_events(actor_id,event_type,subject_key,after_state) values(auth.uid(),'recovery.checkpoint','main',jsonb_build_object('revision',w.revision));
 return jsonb_build_object('protected_revision',w.revision);
 elsif p_action in ('restore','preview') then
 if p_action='restore' and (p_confirm is distinct from 'RESTORE '||p_revision::text or p_revision is null) then raise exception 'Confirmation required'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected then raise exception 'Workspace changed; refresh before restoring'; end if;
 select payload into target from orbit_private.workspace_history where workspace_id='main' and revision=p_revision;
 if not found then raise exception 'Snapshot unavailable'; end if;
 if jsonb_typeof(target) is distinct from 'object' or jsonb_typeof(target->'activities') is distinct from 'array' or jsonb_typeof(target->'members') is distinct from 'array' or jsonb_typeof(target->'customers') is distinct from 'array' or jsonb_typeof(target->'notes') is distinct from 'array' then raise exception 'Invalid recovery payload'; end if;
 perform orbit_private.validate_workspace_payload(target);
 -- Restore operational collections only; existing member identities remain durable.
 target:=jsonb_set(target,'{members}',w.payload->'members');
 if exists(select 1 from public.orbit_intray t where t.status='Organised' and exists(select 1 from jsonb_array_elements(w.payload->'activities') a where a->>'sourceIntrayId'=t.id::text or a->>'id'='tray_'||t.id::text) and not exists(select 1 from jsonb_array_elements(target->'activities') a where a->>'sourceIntrayId'=t.id::text or a->>'id'='tray_'||t.id::text)) then raise exception 'Restore would break organised In-tray links; reconciliation required'; end if;
 if exists(select 1 from public.orbit_workpack_links l where exists(select 1 from jsonb_array_elements(w.payload->'activities') a where a->>'id'=l.activity_id) and not exists(select 1 from jsonb_array_elements(target->'activities') a where a->>'id'=l.activity_id)) then raise exception 'Restore would break document links; reconciliation required'; end if;
 if p_action='preview' then
 return jsonb_build_object('current_revision',w.revision,'target_revision',p_revision,'activities_before',jsonb_array_length(w.payload->'activities'),'activities_after',jsonb_array_length(target->'activities'),'customers_before',jsonb_array_length(w.payload->'customers'),'customers_after',jsonb_array_length(target->'customers'),'notes_before',jsonb_array_length(w.payload->'notes'),'notes_after',jsonb_array_length(target->'notes'),'link_checks_passed',true);
 end if;
 insert into orbit_private.workspace_history(workspace_id,revision,payload,actor,protected) values(w.id,w.revision,w.payload,w.updated_by,true) on conflict(workspace_id,revision) do update set protected=true;
 n=public.orbit_write_workspace(w.revision,target);
 insert into orbit_private.security_events(actor_id,event_type,subject_key,after_state) values(auth.uid(),'recovery.restore','main',jsonb_build_object('restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision));
 return jsonb_build_object('restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision);
 elsif p_action<>'list' then raise exception 'Unknown recovery action';
 end if;
 select jsonb_build_object('max_revisions',s.max_revisions,'max_days',s.max_days,'current_revision',(select revision from public.orbit_workspace where id='main'),'snapshots',coalesce((select jsonb_agg(jsonb_build_object('revision',h.revision,'saved_at',h.saved_at,'protected',h.protected,'activities',jsonb_array_length(h.payload->'activities'),'customers',jsonb_array_length(h.payload->'customers')) order by h.revision desc) from orbit_private.workspace_history h where h.workspace_id='main'),'[]'::jsonb)) into result from orbit_private.recovery_settings s where id=true;
 return result;
end;
$function$;

-- Feature handshake: the client exposes expanded slots only when this migration exists.
CREATE OR REPLACE FUNCTION public.orbit_legacy_roster_limit_v1() RETURNS integer
LANGUAGE sql STABLE SECURITY INVOKER SET search_path TO '' AS $$ SELECT 32767 $$;
REVOKE ALL ON FUNCTION public.orbit_legacy_roster_limit_v1() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.orbit_legacy_roster_limit_v1() TO authenticated;
