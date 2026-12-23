-- Label-only update from inspected live definitions. Review drift before applying.
BEGIN;
CREATE OR REPLACE FUNCTION orbit_private.guard_foreward_nudge()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
 if auth.uid() is null or new.payload is not distinct from old.payload then return new; end if;
 if exists(select 1 from public.orbit_allowed_emails a where a.email=lower(auth.jwt()->>'email') and a.is_active and a.role='admin' and a.executive_role in ('ceo','coo')) then return new; end if;
 if exists (
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance'] from
 jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 except all
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance'] from
 jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'L1 or L2 authorisation required for Foreward nudges' using errcode='42501'; end if;
 if exists (
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance']
 from jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) b where b->>'id'=a->>'id')
 except all
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance']
 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'L1 or L2 authorisation required to remove Foreward nudges' using errcode='42501'; end if;
 if exists (
 select a->>'id', n
 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 and not exists(select 1 from public.orbit_allowed_emails m where m.email=lower(auth.jwt()->>'email') and m.is_active and 'm'||m.member_slot=n->>'to')
 except all
 select a->>'id', n
 from jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'Only the designated recipient may respond to Foreward nudges' using errcode='42501'; end if;
 return new;
end $function$
;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.executive_kit(p_action text, p_subsidiary uuid, p_email text, p_expected_role text, p_role text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE gate jsonb; actor text:=lower(auth.jwt()->>'email'); target_sub record; target_member record; target text:=lower(btrim(p_email)); old_role text; can_legacy boolean; result jsonb;
BEGIN
 gate:=orbit_tenant_internal.registry('list','{}');
 IF gate->>'can_manage' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin access required' USING ERRCODE='42501';END IF;
 -- Preserve the original legacy L1 designation authority and protect the legacy L1.
 can_legacy:=EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=actor AND a.is_active AND a.role='admin' AND a.executive_role='ceo');
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.subsidiary_name,x.display_name),'[]') INTO result FROM (
   SELECT s.id AS subsidiary_id,s.name AS subsidiary_name,s.status AS workspace_status,m.email,i.display_name,m.persona,coalesce(m.executive_role,'none') AS executive_role,m.active,m.member_slot,
    (i.auth_user_id IS NOT NULL AND m.member_slot IS NOT NULL AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL)) AS verified,
    (s.status='active' AND w.activated_at IS NOT NULL AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo') AND i.auth_user_id IS NOT NULL AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL)) AS foreward_access,
    (s.status='active' AND w.activated_at IS NOT NULL AND m.active AND m.persona='admin' AND m.member_slot IS NOT NULL AND i.auth_user_id IS NOT NULL AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL)) AS editable
   FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id AND s.status<>'legacy' LEFT JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=s.id
   UNION ALL
   SELECT s.id,s.name,s.status,a.email,coalesce(nullif(btrim(a.display_name),''),a.email),a.role,coalesce(a.executive_role,'none'),a.is_active,a.member_slot,
    EXISTS(SELECT 1 FROM auth.users u WHERE lower(u.email)=a.email AND u.email_confirmed_at IS NOT NULL),
    (a.is_active AND a.role='admin' AND a.executive_role IN ('ceo','coo')),
    (can_legacy AND a.is_active AND a.role='admin' AND a.executive_role<>'ceo')
   FROM public.orbit_allowed_emails a CROSS JOIN orbit_tenant_internal.subsidiaries s WHERE s.status='legacy'
  ) x;
  RETURN jsonb_build_object('rows',result);
 ELSIF p_action='set' THEN
  IF p_expected_role IS NULL OR p_expected_role NOT IN ('none','ceo','coo') OR p_role IS NULL OR p_role NOT IN ('none','ceo','coo') OR target IS NULL THEN RAISE EXCEPTION 'Invalid executive appointment' USING ERRCODE='22023';END IF;
  SELECT id,name,status INTO target_sub FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
  IF NOT FOUND OR target_sub.status='draft' THEN RAISE EXCEPTION 'Use draft membership setup; activation is not allowed' USING ERRCODE='42501';END IF;
  IF target_sub.status='legacy' THEN
   IF NOT can_legacy OR p_role='ceo' OR p_expected_role='ceo' THEN RAISE EXCEPTION 'Legacy L1 access is protected; only the current L1 can designate a L2' USING ERRCODE='42501';END IF;
   -- Preserve the existing legacy command's lock order, validation and authority.
   LOCK TABLE public.orbit_allowed_emails IN SHARE ROW EXCLUSIVE MODE;
   SELECT a.member_slot,coalesce(a.executive_role,'none') AS executive_role INTO target_member FROM public.orbit_allowed_emails a WHERE a.email=target AND a.is_active AND a.role='admin';
   IF NOT FOUND THEN RAISE EXCEPTION 'Eligible administrator required' USING ERRCODE='42501';END IF;
   IF target_member.executive_role IS DISTINCT FROM p_expected_role THEN RAISE EXCEPTION 'ORBIT_APPOINTMENT_CONFLICT' USING ERRCODE='40001';END IF;
   PERFORM public.orbit_set_executive_role(target_member.member_slot::smallint,p_role);
  ELSE
   IF target_sub.status<>'active' OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=target_sub.id AND w.activated_at IS NOT NULL) THEN RAISE EXCEPTION 'Workspace inactive' USING ERRCODE='42501';END IF;
   SELECT coalesce(a.executive_role,'none') AS executive_role INTO target_member FROM orbit_tenant_internal.memberships a JOIN orbit_tenant_internal.identities i ON i.email=a.email JOIN auth.users u ON u.id=i.auth_user_id AND lower(u.email)=i.email AND u.email_confirmed_at IS NOT NULL WHERE a.subsidiary_id=target_sub.id AND a.email=target AND a.active AND a.persona='admin' AND a.member_slot IS NOT NULL FOR UPDATE OF a;
   IF NOT FOUND THEN RAISE EXCEPTION 'Verified active administrator required' USING ERRCODE='42501';END IF;
   IF target_member.executive_role IS DISTINCT FROM p_expected_role THEN RAISE EXCEPTION 'ORBIT_APPOINTMENT_CONFLICT' USING ERRCODE='40001';END IF;
   UPDATE orbit_tenant_internal.memberships SET executive_role=nullif(p_role,'none') WHERE subsidiary_id=target_sub.id AND email=target;
  END IF;
  INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'executive_appointment',jsonb_build_object('subsidiary_id',target_sub.id,'email',target,'previous_role',p_expected_role,'executive_role',p_role));
  RETURN jsonb_build_object('saved',true,'subsidiary_id',target_sub.id);
 END IF;
 RAISE EXCEPTION 'Unknown executive kit action' USING ERRCODE='22023';
END $function$
;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.registry(p_action text, p_details jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '3s'
AS $function$
DECLARE actor text:=lower(auth.jwt()->>'email'); is_super boolean; s uuid; target text; display text; persona text; exec_role text; active boolean; total int;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=actor AND a.is_active AND a.role='admin') THEN
 RAISE EXCEPTION 'Administrator access required' USING ERRCODE='42501'; END IF;
 SELECT count(*) INTO total FROM orbit_tenant_internal.super_admins sa JOIN public.orbit_allowed_emails a ON a.email=sa.email AND a.is_active AND a.role='admin';
 is_super:=total=2 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins WHERE email=actor) AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=auth.uid() AND lower(u.email)=actor AND u.email_confirmed_at IS NOT NULL);
 IF p_action='list' THEN
 IF NOT is_super THEN RETURN jsonb_build_object('ready',false,'super_admin_count',total,'can_manage',false); END IF;
 RETURN jsonb_build_object('ready',true,'can_manage',true,'super_admin_count',total,
 'subsidiaries',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.status DESC,x.name),'[]'::jsonb) FROM orbit_tenant_internal.subsidiaries x),
 'memberships',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.display_name),'[]'::jsonb) FROM (
 SELECT m.subsidiary_id,m.email,i.display_name,m.persona,m.executive_role,m.active FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries ss ON ss.id=m.subsidiary_id AND ss.status<>'legacy'
 UNION ALL SELECT ss.id,a.email,coalesce(nullif(btrim(a.display_name),''),a.email),a.role,nullif(a.executive_role,'none'),a.is_active FROM public.orbit_allowed_emails a CROSS JOIN orbit_tenant_internal.subsidiaries ss WHERE ss.status='legacy'
 ) x));
 END IF;
 IF NOT is_super THEN RAISE EXCEPTION 'Two confirmed Super Admins required' USING ERRCODE='42501'; END IF;
 IF p_action='create' THEN
 INSERT INTO orbit_tenant_internal.subsidiaries(name) VALUES(btrim(p_details->>'name')) RETURNING id INTO s;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'create_draft',jsonb_build_object('subsidiary_id',s));
 RETURN jsonb_build_object('id',s);
 ELSIF p_action='membership' THEN
 s:=(p_details->>'subsidiary_id')::uuid; target:=lower(btrim(p_details->>'email')); display:=btrim(p_details->>'display_name'); persona:=p_details->>'persona'; exec_role:=nullif(p_details->>'executive_role',''); active:=(p_details->>'active')::boolean;
 IF exec_role IS NOT NULL AND persona IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'L1 and L2 access require Administrator persona' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=s AND status='draft' FOR UPDATE) THEN RAISE EXCEPTION 'Only draft subsidiary memberships can be changed here' USING ERRCODE='42501'; END IF;
 INSERT INTO orbit_tenant_internal.identities(email,display_name) VALUES(target,display) ON CONFLICT(email) DO NOTHING;
 INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,executive_role,active) VALUES(s,target,persona,exec_role,active)
 ON CONFLICT(subsidiary_id,email) DO UPDATE SET persona=EXCLUDED.persona,executive_role=EXCLUDED.executive_role,active=EXCLUDED.active;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'draft_membership',jsonb_build_object('subsidiary_id',s,'email',target,'persona',persona,'executive_role',exec_role,'active',active));
 RETURN jsonb_build_object('saved',true);
 END IF;
 RAISE EXCEPTION 'Unknown registry action' USING ERRCODE='22023';
END;
$function$
;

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
 SELECT m.executive_role INTO exec_role FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.email=actor.email AND m.active AND m.persona='admin';
 IF exec_role IS NULL OR exec_role NOT IN ('ceo','coo') OR (p_mode='ceo_override' AND exec_role<>'ceo') THEN RAISE EXCEPTION 'L1 or L2 authorisation required' USING ERRCODE='42501';END IF;
 IF p_mode IS NULL OR p_mode NOT IN ('standard','custom','ceo_override') OR p_message IS NULL OR length(btrim(p_message)) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Invalid Nudge' USING ERRCODE='22023';END IF;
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
END $function$
;

CREATE OR REPLACE FUNCTION public.orbit_executive_nudge(p_activity text, p_kind text, p_message text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot into slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin' and executive_role in ('ceo','coo');
if auth.uid() is null or slot is null then raise exception 'L1 or L2 authorisation required' using errcode='42501'; end if;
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
end;$function$
;

CREATE OR REPLACE FUNCTION public.orbit_executive_nudge_v2(p_activity text, p_kind text, p_message text, p_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; executive text; pending boolean; recent boolean; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot, executive_role into slot, executive from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin' and executive_role in ('ceo','coo');
if auth.uid() is null or slot is null then raise exception 'L1 or L2 authorisation required' using errcode='42501'; end if;
if p_kind is null or p_kind not in ('Update','Verify','Focus') or length(btrim(coalesce(p_message,''))) not between 1 and 2000 then raise exception 'Invalid nudge'; end if;
if p_mode is null or p_mode not in ('standard','custom','ceo_override') then raise exception 'Invalid nudge mode'; end if;
if p_mode <> 'standard' and p_kind <> 'Focus' then raise exception 'Override applies only to Nudges'; end if;
if p_mode = 'ceo_override' and executive <> 'ceo' then raise exception 'L1 override requires L1 authorisation' using errcode='42501'; end if;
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
end;$function$
;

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
   RAISE EXCEPTION 'Only the L1 may change executive accounts' USING errcode='42501';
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
END $function$
;

CREATE OR REPLACE FUNCTION public.orbit_remove_member(p_email text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE normalized_email text;
BEGIN
 lock table public.orbit_allowed_emails in share row exclusive mode;
 IF auth.uid() IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin'
 ) THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING errcode='42501'; END IF;
 normalized_email:=lower(btrim(coalesce(p_email,'')));
 IF normalized_email=lower(auth.jwt()->>'email') THEN
   RAISE EXCEPTION 'You cannot remove yourself';
 END IF;
 IF EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=normalized_email AND a.executive_role IN ('ceo','coo'))
 AND NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin' AND a.executive_role='ceo') THEN
   RAISE EXCEPTION 'Only the L1 may remove executive accounts' USING errcode='42501';
 END IF;
 DELETE FROM public.orbit_allowed_emails WHERE email=normalized_email;
 IF NOT EXISTS (SELECT 1 FROM public.orbit_allowed_emails WHERE role='admin' AND is_active) THEN
   RAISE EXCEPTION 'At least one active administrator is required';
 END IF;
END $function$
;

CREATE OR REPLACE FUNCTION public.orbit_set_executive_role(p_member_slot smallint, p_executive_role text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 lock table public.orbit_allowed_emails in share row exclusive mode;
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails a where a.email=lower(auth.jwt()->>'email') and a.is_active and a.role='admin' and a.executive_role='ceo') then
  raise exception 'Only the L1 can assign access level' using errcode='42501';
 end if;
 if p_executive_role is null or p_executive_role not in ('none','coo') then raise exception 'Select L2 or No access level'; end if;
 update public.orbit_allowed_emails a set executive_role=p_executive_role
 where a.member_slot=p_member_slot and a.executive_role<>'ceo'
 and (p_executive_role='none' or (a.is_active and a.role='admin'));
 if not found then raise exception 'Select an eligible active administrator; L1 designation cannot be altered here'; end if;
end $function$
;
COMMIT;
