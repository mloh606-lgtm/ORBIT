-- Staged compatibility cutover: one physical request store, legacy read/write facade.
-- Intentionally refuses the cutover if any new legacy requests appeared after the approved cleanup.
BEGIN;
SET LOCAL lock_timeout='5s';
LOCK TABLE public.orbit_intray, orbit_tenant_internal.intray_requests IN ACCESS EXCLUSIVE MODE;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.orbit_intray) THEN RAISE EXCEPTION 'Legacy In-tray is no longer empty; reconcile without deleting'; END IF;
END $$;
ALTER TABLE orbit_tenant_internal.intray_requests
 ADD COLUMN IF NOT EXISTS category text NOT NULL DEFAULT 'Uncategorised',
 ADD COLUMN IF NOT EXISTS assigned_slot smallint,
 ADD COLUMN IF NOT EXISTS organised_at timestamptz,
 ADD COLUMN IF NOT EXISTS retired_at timestamptz,
 ADD COLUMN IF NOT EXISTS attention_activity_id text;
ALTER TABLE orbit_tenant_internal.intray_requests
 ALTER COLUMN id SET DEFAULT gen_random_uuid(),
 ALTER COLUMN created_by SET DEFAULT auth.uid();
-- Legacy clients lack a subsidiary column; only the guarded facade may use the fallback.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.intray_legacy_metadata() RETURNS trigger
 LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE linked text; link_count integer;
BEGIN
 IF NEW.subsidiary_id IS NULL THEN
   NEW.subsidiary_id:='e572a86b-aba4-422f-b404-2d28f30eb324';
 END IF;
 IF NEW.subsidiary_id <> 'e572a86b-aba4-422f-b404-2d28f30eb324' THEN RETURN NEW; END IF;
 IF current_user <> 'postgres' THEN
  IF TG_OP <> 'INSERT' OR auth.uid() IS NULL OR NEW.created_by IS DISTINCT FROM auth.uid()
   OR NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails e WHERE e.email=lower(auth.jwt()->>'email') AND e.is_active AND e.role='admin' AND e.executive_role IN ('ceo','coo')) THEN
    RAISE EXCEPTION 'Assigned authority required' USING ERRCODE='42501';
  END IF;
  IF NEW.status <> 'In-tray' OR NEW.attention_activity_id IS NOT NULL THEN RAISE EXCEPTION 'Invalid request'; END IF;
 END IF;
 IF NEW.attention_activity_id IS NOT NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN
  NEW.version:=greatest(OLD.version+1,NEW.version);
  NEW.updated_at:=now();
  IF OLD.status='Retired' THEN RAISE EXCEPTION 'Retired history is protected'; END IF;
 END IF;
 IF NEW.status='Organised' THEN
  SELECT count(*),min(a->>'id') INTO link_count,linked FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') a WHERE w.id='main' AND (a->>'sourceIntrayId'=NEW.id::text OR a->>'id'='tray_'||NEW.id::text);
  IF link_count<>1 OR linked IS NULL THEN RAISE EXCEPTION 'Organised request must have exactly one linked activity'; END IF;
  NEW.activity_id:=linked;
  NEW.category:='General work';
  NEW.organised_at:=coalesce(NEW.organised_at,now());
  IF NEW.assigned_slot IS NULL THEN
    SELECT substring(a->>'ownerId' from 2)::smallint INTO NEW.assigned_slot FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') a WHERE w.id='main' AND a->>'id'=linked AND a->>'ownerId' ~ '^m[1-9][0-9]{0,3}$';
  END IF;
 ELSIF NEW.status='In-tray' THEN
  NEW.activity_id:=NULL;NEW.category:='Uncategorised';NEW.assigned_slot:=NULL;NEW.organised_at:=NULL;
 ELSIF NEW.status='Retired' THEN
  NEW.activity_id:=NULL; NEW.retired_at:=coalesce(NEW.retired_at,now());
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.intray_legacy_metadata() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER intray_legacy_metadata BEFORE INSERT OR UPDATE ON orbit_tenant_internal.intray_requests FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.intray_legacy_metadata();
ALTER TABLE public.orbit_direction_commitments ADD COLUMN legacy_subsidiary_id uuid GENERATED ALWAYS AS ('e572a86b-aba4-422f-b404-2d28f30eb324'::uuid) STORED;
ALTER TABLE public.orbit_direction_outcomes ADD COLUMN legacy_subsidiary_id uuid GENERATED ALWAYS AS ('e572a86b-aba4-422f-b404-2d28f30eb324'::uuid) STORED;
ALTER TABLE public.orbit_meeting_decisions ADD COLUMN legacy_subsidiary_id uuid GENERATED ALWAYS AS ('e572a86b-aba4-422f-b404-2d28f30eb324'::uuid) STORED;
ALTER TABLE public.orbit_direction_commitments DROP CONSTRAINT orbit_direction_commitments_request_id_fkey, ADD CONSTRAINT orbit_direction_commitments_request_id_fkey FOREIGN KEY (legacy_subsidiary_id,request_id) REFERENCES orbit_tenant_internal.intray_requests(subsidiary_id,id) ON DELETE RESTRICT;
ALTER TABLE public.orbit_direction_outcomes DROP CONSTRAINT orbit_direction_outcomes_request_id_fkey, ADD CONSTRAINT orbit_direction_outcomes_request_id_fkey FOREIGN KEY (legacy_subsidiary_id,request_id) REFERENCES orbit_tenant_internal.intray_requests(subsidiary_id,id) ON DELETE RESTRICT;
ALTER TABLE public.orbit_meeting_decisions DROP CONSTRAINT orbit_meeting_decisions_request_id_fkey, ADD CONSTRAINT orbit_meeting_decisions_request_id_fkey FOREIGN KEY (legacy_subsidiary_id,request_id) REFERENCES orbit_tenant_internal.intray_requests(subsidiary_id,id) ON DELETE RESTRICT;
ALTER TABLE public.orbit_meeting_decisions DROP CONSTRAINT orbit_meeting_decisions_followup_id_fkey, ADD CONSTRAINT orbit_meeting_decisions_followup_id_fkey FOREIGN KEY (legacy_subsidiary_id,followup_id) REFERENCES orbit_tenant_internal.intray_requests(subsidiary_id,id) ON DELETE RESTRICT;
-- Keep the original empty table as a locked rollback artifact; not a second writable store.
ALTER TABLE public.orbit_intray RENAME TO orbit_intray_retired_storage;
REVOKE ALL ON public.orbit_intray_retired_storage FROM PUBLIC,anon,authenticated,service_role;
CREATE VIEW public.orbit_intray WITH (security_barrier=true) AS
 SELECT id,title,description,start_date,due_date,category,status,assigned_slot,created_by,created_at,updated_at,organised_at,retired_at,retired_by,retirement_reason
 FROM orbit_tenant_internal.intray_requests
 WHERE subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324' AND attention_activity_id IS NULL
 AND (current_user='postgres' OR (auth.uid() IS NOT NULL AND EXISTS(SELECT 1 FROM public.orbit_allowed_emails e WHERE e.email=lower(auth.jwt()->>'email') AND e.is_active)))
 WITH LOCAL CHECK OPTION;
REVOKE ALL ON public.orbit_intray FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON public.orbit_intray TO authenticated;
GRANT INSERT(title,description,start_date,due_date) ON public.orbit_intray TO authenticated;
-- Direct status manipulation is retired; the existing guarded RPCs own routing and retirement.
-- Recompile functions referencing the legacy table so rowtypes bind to the facade.
CREATE OR REPLACE FUNCTION public.foreward_bootstrap_v1()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  result jsonb; group_data jsonb; legacy_role text;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RETURN jsonb_build_object('authorized',false);END IF;
  -- Existing subsidiary membership and executive designation are the sole gate.
  group_data:=public.foreward_group_overview_v1();
  IF jsonb_array_length(coalesce(group_data->'subsidiaries','[]'))=0 THEN RETURN jsonb_build_object('authorized',false);END IF;
  SELECT x->>'executive_role' INTO legacy_role FROM jsonb_array_elements(group_data->'subsidiaries') x WHERE x->>'status'='legacy';
  IF legacy_role IS NULL THEN
    RETURN jsonb_build_object('authorized',true,'legacy_authorized',false,'group',group_data);
  END IF;
  SELECT jsonb_build_object(
    'authorized', true,
    'legacy_authorized',true,
    'executive_role',legacy_role,
    'group',group_data,
    'workspace', (SELECT payload FROM public.orbit_workspace WHERE id = 'main'),
    'tray', COALESCE((
      SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at DESC, t.id DESC)
      FROM (SELECT id,title,description,status,category,start_date,due_date,created_at,assigned_slot FROM public.orbit_intray) t
    ), '[]'::jsonb),
    'commitments', COALESCE((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.request_id) FROM public.orbit_direction_commitments c), '[]'::jsonb),
    'outcomes', COALESCE((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.request_id) FROM public.orbit_direction_outcomes o), '[]'::jsonb),
    'organisation', (SELECT to_jsonb(p) FROM (
      SELECT organisation_name,workspace_name,business_type,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config
      FROM public.orbit_organisation WHERE id = true
    ) p)
  ) INTO result;
  RETURN result;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.orbit_approve_harvest_credit(p_id uuid, p_version integer, p_slot smallint, p_start date, p_end date, p_points numeric, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orbit_direction_outcomes%rowtype; v jsonb; line text; n integer; w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; c public.orbit_direction_commitments%rowtype; a jsonb;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'Administrator required'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
select * into t from public.orbit_intray where id=p_id for update;
if not found or t.status is distinct from 'Organised' or t.title not like '[New Shoot] %' then raise exception 'Current organised improvement required'; end if;
select * into c from public.orbit_direction_commitments where request_id=p_id for update;
if not found or c.committed_at is null or c.lead_slot is distinct from t.assigned_slot then raise exception 'Current commitment required'; end if;
select count(*) into n from jsonb_array_elements(w.payload->'activities') x where x->>'sourceIntrayId'=t.id::text or x->>'id'='tray_'||t.id::text;
if n<>1 then raise exception 'Exactly one linked activity required'; end if;
select x into a from jsonb_array_elements(w.payload->'activities') x where x->>'sourceIntrayId'=t.id::text or x->>'id'='tray_'||t.id::text;
if a->>'id' is distinct from c.activity_id or a->>'ownerId' is distinct from 'm'||c.lead_slot::text or not (coalesce(a->>'status','')='Done' or coalesce(a->>'stage','')='Done') or coalesce(a->>'status','') in ('Cancelled','Archived') or coalesce(a->>'stage','') in ('Cancelled','Archived') then raise exception 'Current completed activity required'; end if;
lock table public.orbit_harvest_credits in share row exclusive mode;
select * into o from public.orbit_direction_outcomes where request_id=p_id for update;
if not found or o.status<>'Accepted' or o.version is distinct from p_version or o.commitment_version is distinct from c.version or o.activity_id is distinct from c.activity_id or o.lead_slot is distinct from c.lead_slot or o.reviewed_by is null or o.reviewed_by=o.submitted_by or o.submitted_by=auth.uid() then raise exception 'Current independently accepted outcome required'; end if;
if not exists(select 1 from public.orbit_intray where id=p_id and title like '[New Shoot] %') then raise exception 'Improvement required'; end if;
select count(*),min(x) into n,line from regexp_split_to_table(o.evidence,E'\\r?\
') x where x like 'HARVEST: %';
if n<>1 then raise exception 'One measurement required'; end if;
v:=substring(line from 10)::jsonb;
if v->>'category' is distinct from 'capacity' or v->>'unit' is distinct from 'points' or jsonb_typeof(v->'baseline') is distinct from 'number' or jsonb_typeof(v->'actual') is distinct from 'number' then raise exception 'Capacity measurement required'; end if;
if p_points is null or p_points<=0 or p_points> (v->>'baseline')::numeric-(v->>'actual')::numeric or (v->>'actual')::numeric<0 then raise exception 'Credit exceeds measured benefit'; end if;
if v->>'start' is null or v->>'end' is null or (v->>'start')::date>(v->>'end')::date or (v->>'end')::date>(now() at time zone 'Asia/Kuala_Lumpur')::date or coalesce(btrim(v->>'scope'),'')='' or coalesce(btrim(v->>'proof'),'')='' then raise exception 'Complete measurement evidence required'; end if;
if p_start is null or p_end is null or p_start<current_date or p_end<p_start or p_start<=(v->>'end')::date or p_end-p_start>364 then raise exception 'Invalid future credit period'; end if;
if not exists(select 1 from public.orbit_allowed_emails where member_slot=p_slot and is_active and role<>'observer') then raise exception 'Active beneficiary required'; end if;
if exists(select 1 from public.orbit_harvest_credits where beneficiary_slot=p_slot and period_start<=p_end and period_end>=p_start) then raise exception 'Overlapping credit requires reconciliation'; end if;
insert into public.orbit_harvest_credits(request_id,outcome_version,beneficiary_slot,period_start,period_end,points,reconciliation_note,approved_by) values(p_id,p_version,p_slot,p_start,p_end,p_points,p_note,auth.uid());
end $function$
;

CREATE OR REPLACE FUNCTION public.orbit_direction_response(p_id uuid, p_action text, p_expected_version integer, p_due date DEFAULT NULL::date, p_outcome text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor_slot smallint; w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; a jsonb; n integer; prior public.orbit_direction_commitments%rowtype; saved public.orbit_direction_commitments%rowtype; prior_json jsonb; valid_prior boolean;
begin
 select member_slot into actor_slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role in ('admin','member','lead','pm');
 if auth.uid() is null or actor_slot is null then raise exception 'Active working persona required' using errcode='42501'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found then raise exception 'Workspace unavailable'; end if;
 select * into t from public.orbit_intray where id=p_id for update;
 if not found or t.status<>'Organised' or t.description not ilike '[FOREWARD %' then raise exception 'Direction is not organised'; end if;
 select count(*) into n from jsonb_array_elements(w.payload->'activities') v where v->>'sourceIntrayId'=p_id::text or v->>'id'='tray_'||p_id::text;
 if n<>1 then raise exception 'Direction requires exactly one linked activity'; end if;
 select v into a from jsonb_array_elements(w.payload->'activities') v where v->>'sourceIntrayId'=p_id::text or v->>'id'='tray_'||p_id::text;
 if a->>'ownerId' is distinct from 'm'||actor_slot or t.assigned_slot is distinct from actor_slot then raise exception 'Only the current assigned lead may respond' using errcode='42501'; end if;
 if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is already closed'; end if;
 select * into prior from public.orbit_direction_commitments where request_id=p_id for update;
 if found then prior_json=to_jsonb(prior); end if;
 if coalesce(prior.version,0) is distinct from p_expected_version then raise exception 'Response changed; refresh before submitting'; end if;
 valid_prior=coalesce(prior.lead_slot=actor_slot and prior.activity_id=a->>'id' and prior.acknowledged_by=auth.uid(),false);
 if p_action='acknowledge' then
 if valid_prior then return to_jsonb(prior); end if;
 insert into public.orbit_direction_commitments(request_id,activity_id,lead_slot,acknowledged_by) values(p_id,a->>'id',actor_slot,auth.uid()) on conflict(request_id) do update set activity_id=excluded.activity_id,lead_slot=excluded.lead_slot,acknowledged_by=excluded.acknowledged_by,acknowledged_at=now(),committed_by=null,committed_at=null,committed_due=null,expected_outcome=null,version=orbit_direction_commitments.version+1 returning * into saved;
 elsif p_action='commit' then
 if not valid_prior then raise exception 'Acknowledge the current assignment first'; end if;
 if p_due is null or p_due < (now() at time zone 'Asia/Kuala_Lumpur')::date or length(btrim(coalesce(p_outcome,''))) not between 5 and 2000 then raise exception 'Enter a future or current delivery date and expected outcome'; end if;
 update public.orbit_direction_commitments set committed_by=auth.uid(),committed_at=now(),committed_due=p_due,expected_outcome=btrim(p_outcome),version=version+1 where request_id=p_id returning * into saved;
 else raise exception 'Unknown response action';
 end if;
 insert into orbit_private.direction_commitment_log(request_id,action,actor,before_state,after_state) values(p_id,p_action,auth.uid(),prior_json,to_jsonb(saved));
 return to_jsonb(saved);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.orbit_outcome_response(p_id uuid, p_action text, p_version integer, p_outcome text, p_evidence text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare slot smallint; r text; w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; a jsonb; c public.orbit_direction_commitments%rowtype; o public.orbit_direction_outcomes%rowtype; saved public.orbit_direction_outcomes%rowtype; n integer;
begin
select member_slot,role into slot,r from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active;
if auth.uid() is null or slot is null or r not in ('admin','pm','lead','member') then raise exception 'Working account required'; end if;
select * into w from public.orbit_workspace where id='main' for update;
select * into t from public.orbit_intray where id=p_id for update;
if not found or t.status<>'Organised' or coalesce(t.description,'') not ilike '[FOREWARD %' then raise exception 'Direction unavailable'; end if;
select count(*) into n from jsonb_array_elements(w.payload->'activities') v where v->>'sourceIntrayId'=p_id::text or v->>'id'='tray_'||p_id::text;
if n<>1 then raise exception 'Exactly one linked activity required'; end if;
select v into a from jsonb_array_elements(w.payload->'activities') v where v->>'sourceIntrayId'=p_id::text or v->>'id'='tray_'||p_id::text;
if lower(coalesce(a->>'status','')) in ('cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('cancelled','canceled','archived') or not (lower(coalesce(a->>'status','')) in ('done','complete','completed','closed') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed')) then raise exception 'Work must be completed and not cancelled'; end if;
select * into c from public.orbit_direction_commitments where request_id=p_id;
if not found or c.committed_at is null or c.activity_id is distinct from a->>'id' or a->>'ownerId' is distinct from 'm'||c.lead_slot or t.assigned_slot is distinct from c.lead_slot then raise exception 'Current commitment required'; end if;
select * into o from public.orbit_direction_outcomes where request_id=p_id for update;
if coalesce(o.version,0) is distinct from p_version then raise exception 'Outcome changed; refresh'; end if;
if p_action='submit' then
if slot<>c.lead_slot or c.committed_by is distinct from auth.uid() then raise exception 'Only committed lead may submit'; end if;
if o.status in ('Accepted','Submitted') and o.commitment_version=c.version and o.activity_id=c.activity_id then raise exception 'Outcome already submitted or accepted'; end if;
if length(btrim(coalesce(p_outcome,''))) not between 5 and 4000 or length(btrim(coalesce(p_evidence,''))) not between 5 and 4000 then raise exception 'Outcome and evidence required'; end if;
insert into public.orbit_direction_outcomes(request_id,activity_id,lead_slot,commitment_version,submitted_by,outcome,evidence,status) values(p_id,c.activity_id,slot,c.version,auth.uid(),btrim(p_outcome),btrim(p_evidence),'Submitted') on conflict(request_id) do update set activity_id=excluded.activity_id,lead_slot=excluded.lead_slot,commitment_version=excluded.commitment_version,submitted_by=excluded.submitted_by,submitted_at=now(),outcome=excluded.outcome,evidence=excluded.evidence,status='Submitted',reviewed_by=null,reviewed_at=null,review_note=null,version=orbit_direction_outcomes.version+1 returning * into saved;
elsif p_action in ('accept','return') then
if r<>'admin' or o.submitted_by=auth.uid() then raise exception 'Independent administrator review required'; end if;
if o.status is distinct from 'Submitted' or o.commitment_version is distinct from c.version or o.activity_id is distinct from c.activity_id then raise exception 'Current submission required'; end if;
if length(coalesce(p_note,''))>4000 or (p_action='return' and length(btrim(coalesce(p_note,'')))<5) then raise exception 'Review reason required for return'; end if;
update public.orbit_direction_outcomes set status=case when p_action='accept' then 'Accepted' else 'Returned' end,reviewed_by=auth.uid(),reviewed_at=now(),review_note=btrim(coalesce(p_note,'')),version=version+1 where request_id=p_id returning * into saved;
else raise exception 'Unknown action'; end if;
insert into orbit_private.outcome_log(request_id,actor,action,before_state,after_state) values(p_id,auth.uid(),p_action,to_jsonb(o),to_jsonb(saved));
return to_jsonb(saved);
end;$function$
;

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
$function$
;

CREATE OR REPLACE FUNCTION public.orbit_reconnect_activity(p_request uuid, p_activity text, p_revision bigint, p_updated timestamp with time zone, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; a jsonb; n bigint; idx integer;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status is distinct from 'Organised' then raise exception 'Request changed; rerun checks'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') x where x->>'sourceIntrayId'=t.id::text or x->>'id'='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id or activity_id=p_activity) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id or activity_id=p_activity) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where activity_id='tray_'||t.id::text) then raise exception 'Conflicting links or dependent records'; end if;
if p_activity is null or p_activity='' or (select count(*) from jsonb_array_elements(w.payload->'activities') x where x->>'id'=p_activity)<>1 then raise exception 'Activity missing or duplicate'; end if;
select x, (ord-1)::integer into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as j(x,ord) where x->>'id'=p_activity;
if coalesce(a->>'sourceIntrayId','')<>'' or left(p_activity,5)='tray_' or t.assigned_slot is null or a->>'ownerId' is distinct from 'm'||t.assigned_slot::text then raise exception 'Activity already linked or owner mismatch'; end if;
if lower(coalesce(a->>'status','')) in ('cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('cancelled','canceled','archived') then raise exception 'Activity cancelled or archived'; end if;
if p_confirm is null then return jsonb_build_object('eligible',true,'request_title',t.title,'activity_title',a->>'title'); end if;
if p_confirm is distinct from 'RECONNECT ACTIVITY' then raise exception 'Confirmation required'; end if;
n=public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'sourceIntrayId'],to_jsonb(t.id::text),true));
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'reconnect',jsonb_build_object('prior_status',t.status,'prior_slot',t.assigned_slot,'prior_revision',w.revision,'activity_id',p_activity));
insert into orbit_private.security_events(actor_id,event_type,subject_key,after_state) values(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('activity_id',p_activity,'revision',n));
return jsonb_build_object('reconnected',true,'revision',n);
end; $function$
;

CREATE OR REPLACE FUNCTION public.orbit_reconnect_replace(p_request uuid, p_revision bigint, p_updated timestamp with time zone, p_reason text, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; a jsonb; n bigint; actor_slot integer;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
if p_reason is null or char_length(btrim(p_reason)) not between 20 and 2000 then raise exception 'Provide a recovery reason of 20–2000 characters'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status is distinct from 'Organised' or t.assigned_slot is null then raise exception 'Request changed or has no assigned lead'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') x where x->>'sourceIntrayId'=t.id::text or x->>'id'='tray_'||t.id::text or lower(btrim(x->>'title'))=lower(btrim(t.title))) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id or activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id or activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) then raise exception 'Existing activity or dependent record requires manual review'; end if;
select member_slot into actor_slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin';
if actor_slot is null or not exists(select 1 from public.orbit_allowed_emails where member_slot=t.assigned_slot and is_active and role<>'observer') then raise exception 'Active recovery creator and assigned lead required'; end if;
a=jsonb_build_object('id','tray_'||t.id::text,'sourceIntrayId',t.id::text,'recoveryReplacement',true,'title',t.title,'notes',coalesce(t.description,''),'ownerId','m'||t.assigned_slot::text,'createdBy','m'||actor_slot::text,'createdAt',to_char(now() at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),'date',coalesce(t.due_date::text,''),'startDate',coalesce(t.start_date::text,''),'type','To-do','status','Planned','stage','To do','priority','Normal','progress',0,'storyPoints',0,'blocked',false,'customerId','','dependsOn','','location','','sprintId','','time','','coLeadId','');
if p_confirm is null then return jsonb_build_object('eligible',true,'activity',a); end if;
if p_confirm is distinct from 'CREATE REPLACEMENT' then raise exception 'Confirmation required'; end if;
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'replacement',jsonb_build_object('prior_status',t.status,'prior_slot',t.assigned_slot,'prior_revision',w.revision,'reason',p_reason,'activity_id',a->>'id','creator_slot',actor_slot));
n=public.orbit_write_workspace(w.revision,jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(a)));

insert into orbit_private.security_events(actor_id,event_type,subject_key,after_state) values(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('action','replacement','activity_id',a->>'id','reason',p_reason,'revision',n));
return jsonb_build_object('created',true,'revision',n);
end; $function$
;

CREATE OR REPLACE FUNCTION public.orbit_reconnect_return(p_request uuid, p_revision bigint, p_updated timestamp with time zone, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status is distinct from 'Organised' then raise exception 'Request changed; rerun checks'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') a where a->>'sourceIntrayId'=t.id::text or a->>'id'='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where activity_id='tray_'||t.id::text) then raise exception 'Linked records exist; manual review required'; end if;
if p_confirm is null then return jsonb_build_object('eligible',true,'title',t.title,'request_id',t.id,'status','In-tray'); end if;
if p_confirm is distinct from 'RETURN TO IN-TRAY' then raise exception 'Confirmation required'; end if;
update public.orbit_intray set status='In-tray',category='Uncategorised',assigned_slot=null,organised_at=null,updated_at=now() where id=t.id;
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'return',jsonb_build_object('prior_status',t.status,'prior_slot',t.assigned_slot,'prior_revision',w.revision));
insert into orbit_private.security_events(actor_id,event_type,subject_key,before_state,after_state) values(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('status',t.status,'assigned_slot',t.assigned_slot),jsonb_build_object('status','In-tray'));
return jsonb_build_object('returned',true,'request_id',t.id);
end; $function$
;

CREATE OR REPLACE FUNCTION public.orbit_record_meeting_decision(p_request uuid, p_week date, p_decision text, p_disposition text, p_followup text, p_due date, p_assignee smallint)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t public.orbit_intray%rowtype; f uuid; d uuid; assignee_name text;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'Administrator required'; end if;
if p_assignee is not null then select display_name into assignee_name from public.orbit_allowed_emails where member_slot=p_assignee and is_active; if not found then raise exception 'Invalid assignee'; end if; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or (coalesce(t.description,'') not ilike '[FOREWARD Discussion]%' and coalesce(t.description,'') not ilike '[AGENDA Manual]%') then raise exception 'Agenda item unavailable'; end if;
if p_week is null or extract(isodow from p_week)<>1 or p_week>(now() at time zone 'Asia/Kuala_Lumpur')::date or p_week+6<(t.created_at at time zone 'Asia/Kuala_Lumpur')::date then raise exception 'Invalid meeting week'; end if;
if exists(select 1 from public.orbit_meeting_decisions where request_id=p_request and meeting_week>=p_week) then raise exception 'Decision already recorded for this or a later week'; end if;
if p_disposition='Follow-up' then
if length(btrim(coalesce(p_followup,''))) not between 5 and 500 or p_due is null or p_due<(now() at time zone 'Asia/Kuala_Lumpur')::date then raise exception 'Follow-up title and delivery date required'; end if;
insert into public.orbit_intray(title,description,due_date,created_by) values(btrim(p_followup),'[FOREWARD Action] [Meeting follow-up] '||btrim(p_decision)||chr(10)||'Related agenda request: '||p_request::text,p_due,auth.uid()) returning id into f;
end if;
insert into public.orbit_meeting_decisions(request_id,meeting_week,decision,disposition,followup_id,created_by,assignee_slot,assignee_name) values(p_request,p_week,btrim(p_decision),p_disposition,f,auth.uid(),p_assignee,assignee_name) returning id into d;
return d;
end;$function$
;

CREATE OR REPLACE FUNCTION public.orbit_record_meeting_decision(p_request uuid, p_week date, p_decision text, p_disposition text, p_followup text, p_due date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t public.orbit_intray%rowtype; f uuid; d uuid;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'Administrator required'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or coalesce(t.description,'') not ilike '[FOREWARD Discussion]%' then raise exception 'Agenda item unavailable'; end if;
if p_week is null or extract(isodow from p_week)<>1 or p_week>(now() at time zone 'Asia/Kuala_Lumpur')::date or p_week+6<(t.created_at at time zone 'Asia/Kuala_Lumpur')::date then raise exception 'Invalid meeting week'; end if;
if exists(select 1 from public.orbit_meeting_decisions where request_id=p_request and meeting_week>=p_week) then raise exception 'Decision already recorded for this or a later week'; end if;
if p_disposition='Follow-up' then
if length(btrim(coalesce(p_followup,''))) not between 5 and 500 or p_due is null or p_due<(now() at time zone 'Asia/Kuala_Lumpur')::date then raise exception 'Follow-up title and delivery date required'; end if;
insert into public.orbit_intray(title,description,due_date,created_by) values(btrim(p_followup),'[FOREWARD Action] [Meeting follow-up] '||btrim(p_decision)||chr(10)||'Related agenda request: '||p_request::text,p_due,auth.uid()) returning id into f;
end if;
insert into public.orbit_meeting_decisions(request_id,meeting_week,decision,disposition,followup_id,created_by) values(p_request,p_week,btrim(p_decision),p_disposition,f,auth.uid()) returning id into d;
return d;
end;$function$
;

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
$function$
;

CREATE OR REPLACE FUNCTION public.orbit_recovery_receipts(p_before bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
return coalesce((select jsonb_agg(to_jsonb(r) order by r.id desc) from (select h.id,h.request_id,h.actor_id,h.action,h.recorded_at,h.evidence,t.title from orbit_private.recovery_receipts h left join public.orbit_intray t on t.id=h.request_id where p_before is null or h.id<p_before order by h.id desc limit 50) r),'[]'::jsonb);
end; $function$
;

CREATE OR REPLACE FUNCTION public.orbit_retire_request(p_request uuid, p_revision bigint, p_updated timestamp with time zone, p_reason text, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype;
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
if p_reason is null or char_length(btrim(p_reason)) not between 20 and 2000 then raise exception 'Provide a retirement reason of 20–2000 characters'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status not in ('Organised','In-tray') then raise exception 'Request changed; rerun checks'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') x where x->>'sourceIntrayId'=t.id::text or x->>'id'='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where activity_id='tray_'||t.id::text) then raise exception 'Linked records exist; manual review required'; end if;
if p_confirm is null then return jsonb_build_object('eligible',true,'title',t.title); end if;
if p_confirm is distinct from 'RETIRE REQUEST' then raise exception 'Confirmation required'; end if;
update public.orbit_intray set status='Retired',retired_at=now(),retired_by=auth.uid(),retirement_reason=btrim(p_reason),updated_at=now() where id=t.id;
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'retire',jsonb_build_object('prior_status',t.status,'prior_slot',t.assigned_slot,'prior_revision',w.revision,'reason',p_reason));
insert into orbit_private.security_events(actor_id,event_type,subject_key,before_state,after_state) values(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('status',t.status),jsonb_build_object('status','Retired','reason',p_reason));
return jsonb_build_object('retired',true);
end; $function$
;

CREATE OR REPLACE FUNCTION public.orbit_route_request(p_id uuid, p_lead integer, p_colead integer, p_project uuid, p_customer text, p_start date, p_due date, p_notes text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; actor_slot smallint; project_name text:=''; project_customer text; existing jsonb; task jsonb; result_revision bigint; lead_key text; co_key text;
begin
 select member_slot into actor_slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin';
 if auth.uid() is null or actor_slot is null then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
 if p_lead is null or not exists(select 1 from public.orbit_allowed_emails where member_slot=p_lead and is_active) then raise exception 'Choose an active lead'; end if;
 if p_colead is not null and (p_colead=p_lead or not exists(select 1 from public.orbit_allowed_emails where member_slot=p_colead and is_active)) then raise exception 'Choose a different active co-lead'; end if;
 if p_start is null or p_due is null or p_start>p_due then raise exception 'Invalid dates'; end if;
 lead_key='m'||p_lead; co_key=coalesce('m'||p_colead,'');
 select * into w from public.orbit_workspace where id='main' for update;
 if not found then raise exception 'Workspace unavailable'; end if;
 select * into t from public.orbit_intray where id=p_id for update;
 if not found then raise exception 'Request unavailable'; end if;
 select a into existing from jsonb_array_elements(w.payload->'activities') a where a->>'sourceIntrayId'=p_id::text or a->>'id'='tray_'||p_id::text limit 1;
 if t.status not in ('Organised','In-tray') then raise exception 'Request is not awaiting organisation'; end if;
 if t.status='Organised' and existing is null then raise exception 'Organised request has no linked activity; reconciliation required'; end if;
 if existing is not null then
  if (existing->>'ownerId') is distinct from lead_key or coalesce(existing->>'coLeadId','') is distinct from co_key or coalesce(existing->>'projectId','') is distinct from coalesce(p_project::text,'') or coalesce(existing->>'customerId','') is distinct from coalesce(p_customer,'') or (existing->>'date') is distinct from p_due::text or (existing->>'startDate') is distinct from p_start::text then raise exception 'Existing assignment differs; review original activity before retrying'; end if;
  if t.status='Organised' then return 'Already organised'; end if;
 else
  if coalesce(p_customer,'')<>'' and not exists(select 1 from jsonb_array_elements(w.payload->'customers') a where a->>'id'=p_customer) then raise exception 'Customer unavailable'; end if;
  if p_project is not null then
   select name,customer_id::text into project_name,project_customer from public.orbit_projects where id=p_project;
   if not found then raise exception 'Project unavailable'; end if;
   if coalesce(project_customer,'')<>'' and project_customer<>coalesce(p_customer,'') then raise exception 'Project customer mismatch'; end if;
  end if;
  task=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'type','To-do','startDate',p_start::text,'date',p_due::text,'time','','customerId',coalesce(p_customer,''),'projectId',coalesce(p_project::text,''),'projectName',coalesce(project_name,''),'ownerId',lead_key,'coLeadId',co_key,'createdBy','m'||actor_slot,'stage','To do','status','Planned','priority','Normal','storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','notes',concat_ws(chr(10),nullif(t.description,''),nullif(btrim(coalesce(p_notes,'')),'')),'createdAt',now());
  result_revision=public.orbit_write_workspace(w.revision,jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(task)));
 end if;
 update public.orbit_intray set status='Organised',category='General work',assigned_slot=p_lead,organised_at=now(),updated_at=now() where id=p_id;
 return 'Organised';
end;
$function$
;

CREATE OR REPLACE FUNCTION public.orbit_system_health()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; validation_error text; result jsonb;
begin
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
 select * into w from public.orbit_workspace where id='main';
 if not found then raise exception 'Workspace unavailable'; end if;
 begin perform orbit_private.validate_workspace_payload(w.payload); exception when others then validation_error=sqlerrm; end;
 with a as (select value v from jsonb_array_elements(w.payload->'activities')), c as (select value v from jsonb_array_elements(w.payload->'customers')), links as (
 select t.id,t.title,t.status,t.assigned_slot,t.created_at,t.updated_at,t.due_date,t.description,
 (select count(*) from a where a.v->>'sourceIntrayId'=t.id::text or a.v->>'id'='tray_'||t.id::text) linked_count,
 (select v from a where a.v->>'sourceIntrayId'=t.id::text or a.v->>'id'='tray_'||t.id::text limit 1) linked_activity
 from public.orbit_intray t
 ), exceptions as (select * from links where (status='In-tray' and linked_count>0) or (status='Organised' and linked_count<>1))
 select jsonb_build_object('checked_at',now(),'revision',w.revision,'updated_at',w.updated_at,'activities',(select count(*) from a),'customers',(select count(*) from c),'admins',(select count(*) from public.orbit_allowed_emails where role='admin' and is_active),'validation_error',validation_error,'duplicate_activities',(select count(*)-count(distinct v->>'id') from a),'duplicate_customers',(select count(*)-count(distinct v->>'id') from c),'invalid_customer_links',(select count(*) from a where coalesce(v->>'customerId','')<>'' and not exists(select 1 from c where c.v->>'id'=a.v->>'customerId')),'orphan_workpacks',(select count(*) from public.orbit_workpack_links l where not exists(select 1 from a where a.v->>'id'=l.activity_id)),'orphan_activity_requests',(select count(*) from a where coalesce(v->>'sourceIntrayId','')<>'' and not exists(select 1 from public.orbit_intray t where t.id::text=a.v->>'sourceIntrayId')),'pending',(select count(*) from links where status='In-tray'),'exceptions',coalesce((select jsonb_agg(to_jsonb(e) order by e.created_at) from exceptions e),'[]'::jsonb),'recovery',(select jsonb_build_object('enabled',enabled,'max_revisions',max_revisions,'max_days',max_days,'snapshots',(select count(*) from orbit_private.workspace_history),'bytes',pg_total_relation_size('orbit_private.workspace_history'::regclass)) from orbit_private.recovery_settings where id=true),'history',coalesce((select jsonb_agg(to_jsonb(h) order by h.created_at desc) from (select request_id,action,reason,created_at from orbit_private.reconciliation_log order by id desc limit 30) h),'[]'::jsonb)) into result;
 return result;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.orbit_valid_harvest_credits()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active) then raise exception 'Access denied' using errcode='42501'; end if;
return coalesce((select jsonb_agg(jsonb_build_object('request_id',h.request_id,'outcome_version',h.outcome_version,'beneficiary_slot',h.beneficiary_slot,'period_start',h.period_start,'period_end',h.period_end,'points',h.points)) from public.orbit_harvest_credits h join public.orbit_intray t on t.id=h.request_id join public.orbit_direction_outcomes o on o.request_id=t.id join public.orbit_direction_commitments c on c.request_id=t.id join public.orbit_workspace w on w.id='main' where t.status='Organised' and t.title like '[New Shoot] %' and o.status='Accepted' and o.version=h.outcome_version and o.commitment_version=c.version and o.activity_id=c.activity_id and o.lead_slot=c.lead_slot and c.lead_slot=t.assigned_slot and c.committed_at is not null and o.reviewed_by is not null and o.reviewed_by<>o.submitted_by and h.period_end >= (now() at time zone 'Asia/Kuala_Lumpur')::date and exists(select 1 from public.orbit_allowed_emails e where e.email=h.beneficiary_email and e.member_slot=h.beneficiary_slot and e.is_active and e.role<>'observer') and (select count(*) from jsonb_array_elements(w.payload->'activities') a where a->>'sourceIntrayId'=t.id::text or a->>'id'='tray_'||t.id::text)=1 and exists(select 1 from jsonb_array_elements(w.payload->'activities') a where (a->>'sourceIntrayId'=t.id::text or a->>'id'='tray_'||t.id::text) and a->>'id'=c.activity_id and a->>'ownerId'='m'||c.lead_slot::text and (a->>'status'='Done' or a->>'stage'='Done') and lower(coalesce(a->>'status','')) not in ('cancelled','canceled','archived') and lower(coalesce(a->>'stage','')) not in ('cancelled','canceled','archived'))),'[]'::jsonb);
end; $function$
;
NOTIFY pgrst, 'reload schema';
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
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id),'[]') INTO rows FROM (SELECT q.id,q.title,q.description,q.start_date,q.due_date,q.status,q.activity_id,q.created_at,q.updated_at,q.version,q.retirement_reason FROM orbit_tenant_internal.intray_requests q WHERE q.subsidiary_id=p_subsidiary AND q.attention_activity_id IS NULL ORDER BY q.created_at DESC,q.id LIMIT 1001) r;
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
  IF t.attention_activity_id IS NOT NULL OR t.created_by IS DISTINCT FROM auth.uid() OR t.title IS DISTINCT FROM title OR t.description IS DISTINCT FROM description OR t.start_date IS DISTINCT FROM start_on OR t.due_date IS DISTINCT FROM due_on THEN RAISE EXCEPTION 'Request identifier already used' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501';END IF;
  IF p_version IS DISTINCT FROM t.version OR p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Request or workspace changed; reload' USING ERRCODE='40001';END IF;
  IF t.status<>'In-tray' THEN RAISE EXCEPTION 'Request already organised or retired' USING ERRCODE='22023';END IF;
  IF p_action='retire' THEN
   notes:=btrim(p_fields->>'reason');
   IF notes IS NULL OR length(notes) NOT BETWEEN 20 AND 2000 THEN RAISE EXCEPTION 'Retirement reason required (20–2000 characters)' USING ERRCODE='22023';END IF;
   IF a.status='legacy' THEN
    PERFORM public.orbit_retire_request(p_id,w.revision,t.updated_at,notes,'RETIRE REQUEST');
    SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
   ELSE
   UPDATE orbit_tenant_internal.intray_requests SET status='Retired',retirement_reason=notes,retired_by=auth.uid(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
   END IF;
  ELSE
   lead:=p_fields->>'lead';co:=coalesce(p_fields->>'co_lead','');customer:=coalesce(p_fields->>'customer','');project:=coalesce(p_fields->>'project','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;notes:=coalesce(p_fields->>'notes','');
   IF lead IS NULL OR lead=co OR start_on IS NULL OR due_on IS NULL OR start_on>due_on OR length(notes)>10000 THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
   IF a.status='legacy' THEN
    IF NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=lead FOR SHARE OF m) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=co FOR SHARE OF m)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   ELSE
   IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=lead FOR SHARE OF m,i) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=co FOR SHARE OF m,i)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   END IF;
   IF customer<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'customers') x WHERE x->>'id'=customer) THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501';END IF;
   IF a.status='legacy' THEN
    PERFORM public.orbit_route_request(p_id,substring(lead from 2)::integer, nullif(substring(co from 2),'')::integer, nullif(project,'')::uuid,customer,start_on,due_on,notes);
    SELECT revision INTO nextrev FROM public.orbit_workspace WHERE id='main';
    SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
   ELSE
   IF project<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(w.payload->'projects','[]')) x WHERE x->>'id'=project AND x->>'status' NOT IN ('Archived','Done','Cancelled')) THEN RAISE EXCEPTION 'Project unavailable' USING ERRCODE='42501';END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'='tray_'||p_id::text OR x->>'sourceIntrayId'=p_id::text) THEN RAISE EXCEPTION 'Request already linked; review existing activity' USING ERRCODE='40001';END IF;
   act:=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'createdBy',mid,'assignedBy',mid,'ownerId',lead,'coLeadId',co,'type','To-do','date',due_on::text,'startDate',start_on::text,'time','','status','Planned','stage','To do','priority','Normal','notes',concat_ws(chr(10),nullif(t.description,''),nullif(notes,'')),'customerId',customer,'projectId',project,'createdAt',now(),'storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','checklist','[]'::jsonb);
   newp:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(act));
   IF pg_column_size(newp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
   UPDATE orbit_tenant_internal.workspace_snapshots SET payload=newp,revision=revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO nextrev;
   UPDATE orbit_tenant_internal.intray_requests SET status='Organised',activity_id=act->>'id',version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
   END IF;
  END IF;
 END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'intray_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'version',t.version));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'activity_id',t.activity_id,'version',t.version,'revision',coalesce(nextrev,w.revision));
END $function$
;
COMMIT;
