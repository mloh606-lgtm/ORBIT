-- Read/negative-authorization checks; all synthetic records are rolled back.
BEGIN;
DO $test$
DECLARE s uuid;u uuid:=gen_random_uuid();v uuid:=gen_random_uuid();e text:='orbit-security-'||u||'@example.invalid'; outsider text:='orbit-outsider-'||v||'@example.invalid';
 c record; actor record; n bigint; msg text; code text; pass integer:=0; grant_count integer:=0; prior jsonb; prior_revision bigint; prior_memberships jsonb;
BEGIN
 SELECT payload,revision INTO prior,prior_revision FROM public.orbit_workspace WHERE id='main';
 SELECT jsonb_agg(to_jsonb(a) ORDER BY email) INTO prior_memberships FROM public.orbit_allowed_emails a;
 INSERT INTO orbit_tenant_internal.subsidiaries(name) VALUES('Security QA '||u) RETURNING id INTO s;
 INSERT INTO orbit_tenant_internal.identities(email,display_name,auth_user_id) VALUES(e,'Security QA executive',u);
 INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,executive_role,active,member_slot) VALUES(s,e,'admin','ceo',true,1);
 UPDATE orbit_tenant_internal.subsidiaries SET status='active' WHERE id=s;
 UPDATE orbit_tenant_internal.workspace_snapshots SET activated_at=now() WHERE subsidiary_id=s;
 FOR c IN SELECT * FROM (VALUES
('orbit_admin_members()','select count(*) from public.orbit_admin_members()','ORBIT_ADMIN_REQUIRED'),
('orbit_approve_harvest_credit(uuid,integer,smallint,date,date,numeric,text)','select count(*) from public.orbit_approve_harvest_credit(NULL::uuid,NULL::integer,NULL::smallint,NULL::date,NULL::date,NULL::numeric,NULL::text)','Administrator required'),
('orbit_capacity_baseline(bigint,integer,numeric,integer)','select count(*) from public.orbit_capacity_baseline(NULL::bigint,NULL::integer,NULL::numeric,NULL::integer)','Active membership required'),
('orbit_cookie_adjust(text,integer,text,boolean)','select count(*) from public.orbit_cookie_adjust(NULL::text,NULL::integer,NULL::text,NULL::boolean)','Administrator required'),
('orbit_cookie_refresh()','select count(*) from public.orbit_cookie_refresh()','Access denied'),
('orbit_direction_response(uuid,text,integer,date,text)','select count(*) from public.orbit_direction_response(NULL::uuid,NULL::text,NULL::integer,NULL::date,NULL::text)','Active working persona required'),
('orbit_executive_authorisations()','select count(*) from public.orbit_executive_authorisations()','Administrator required'),
('orbit_executive_nudge(text,text,text)','select count(*) from public.orbit_executive_nudge(NULL::text,NULL::text,NULL::text)','CEO or COO authorisation required'),
('orbit_executive_nudge_v2(text,text,text,text)','select count(*) from public.orbit_executive_nudge_v2(NULL::text,NULL::text,NULL::text,NULL::text)','CEO or COO authorisation required'),
('orbit_manage_member(text,smallint,text,text,boolean)','select count(*) from public.orbit_manage_member(NULL::text,NULL::smallint,NULL::text,NULL::text,NULL::boolean)','ORBIT_ADMIN_REQUIRED'),
('orbit_outcome_response(uuid,text,integer,text,text,text)','select count(*) from public.orbit_outcome_response(NULL::uuid,NULL::text,NULL::integer,NULL::text,NULL::text,NULL::text)','Working account required'),
('orbit_project_directory()','select count(*) from public.orbit_project_directory()',''),
('orbit_reconcile_request(uuid,text,text,bigint,timestamp with time zone)','select count(*) from public.orbit_reconcile_request(NULL::uuid,NULL::text,NULL::text,NULL::bigint,NULL::timestamp with time zone)','ORBIT_ADMIN_REQUIRED'),
('orbit_reconnect_activity(uuid,text,bigint,timestamp with time zone,text)','select count(*) from public.orbit_reconnect_activity(NULL::uuid,NULL::text,NULL::bigint,NULL::timestamp with time zone,NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_reconnect_replace(uuid,bigint,timestamp with time zone,text,text)','select count(*) from public.orbit_reconnect_replace(NULL::uuid,NULL::bigint,NULL::timestamp with time zone,NULL::text,NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_reconnect_return(uuid,bigint,timestamp with time zone,text)','select count(*) from public.orbit_reconnect_return(NULL::uuid,NULL::bigint,NULL::timestamp with time zone,NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_record_meeting_decision(uuid,date,text,text,text,date,smallint)','select count(*) from public.orbit_record_meeting_decision(NULL::uuid,NULL::date,NULL::text,NULL::text,NULL::text,NULL::date,NULL::smallint)','Administrator required'),
('orbit_record_meeting_decision(uuid,date,text,text,text,date)','select count(*) from public.orbit_record_meeting_decision(NULL::uuid,NULL::date,NULL::text,NULL::text,NULL::text,NULL::date)','Administrator required'),
('orbit_recording_history(bigint,integer)','select count(*) from public.orbit_recording_history(NULL::bigint,NULL::integer)','Administrator required'),
('orbit_recording_prune(text)','select count(*) from public.orbit_recording_prune(NULL::text)','Administrator required'),
('orbit_recording_settings(text,boolean,integer,boolean)','select count(*) from public.orbit_recording_settings(NULL::text,NULL::boolean,NULL::integer,NULL::boolean)','Administrator required'),
('orbit_recording_storage()','select count(*) from public.orbit_recording_storage()','Administrator required'),
('orbit_recovery_manage(text,integer,integer,bigint,bigint,text)','select count(*) from public.orbit_recovery_manage(NULL::text,NULL::integer,NULL::integer,NULL::bigint,NULL::bigint,NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_recovery_receipts(bigint)','select count(*) from public.orbit_recovery_receipts(NULL::bigint)','ORBIT_ADMIN_REQUIRED'),
('orbit_recovery_status(boolean)','select count(*) from public.orbit_recovery_status(NULL::boolean)','ORBIT_ADMIN_REQUIRED'),
('orbit_remove_member(text)','select count(*) from public.orbit_remove_member(NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_retire_request(uuid,bigint,timestamp with time zone,text,text)','select count(*) from public.orbit_retire_request(NULL::uuid,NULL::bigint,NULL::timestamp with time zone,NULL::text,NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_route_request(uuid,integer,integer,uuid,text,date,date,text)','select count(*) from public.orbit_route_request(NULL::uuid,NULL::integer,NULL::integer,NULL::uuid,NULL::text,NULL::date,NULL::date,NULL::text)','ORBIT_ADMIN_REQUIRED'),
('orbit_set_executive_role(smallint,text)','select count(*) from public.orbit_set_executive_role(NULL::smallint,NULL::text)','Only the CEO can assign executive designation'),
('orbit_system_health()','select count(*) from public.orbit_system_health()','ORBIT_ADMIN_REQUIRED'),
('orbit_team_roster()','select count(*) from public.orbit_team_roster()','ORBIT_ACCESS_DENIED'),
('orbit_valid_harvest_credits()','select count(*) from public.orbit_valid_harvest_credits()','Access denied'),
('orbit_write_workspace(bigint,jsonb)','select count(*) from public.orbit_write_workspace(NULL::bigint,NULL::jsonb)','ORBIT_ACCESS_DENIED')
 ) AS checks(signature,invocation,expected)
 LOOP
  IF has_function_privilege('anon','public.'||c.signature,'execute') THEN RAISE EXCEPTION 'Anonymous grant: %',c.signature; END IF;
  IF NOT has_function_privilege('authenticated','public.'||c.signature,'execute') THEN RAISE EXCEPTION 'Unexpected grant change: %',c.signature; END IF;
  grant_count:=grant_count+1;
  FOR actor IN SELECT * FROM (VALUES (u,e),(v,outsider)) AS actors(uid,email)
  LOOP
   PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor.uid,'email',actor.email,'role','authenticated')::text,true);
   EXECUTE 'SET LOCAL ROLE authenticated';
   msg:=NULL;code:=NULL;n:=NULL;
   BEGIN
    EXECUTE c.invocation INTO n;
   EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS msg=MESSAGE_TEXT, code=RETURNED_SQLSTATE;
   END;
   EXECUTE 'RESET ROLE';
   IF c.expected='' THEN
    IF msg IS NOT NULL OR n IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'Directory leak or error: % (% / %)',c.signature,msg,n; END IF;
   ELSE
    IF msg IS DISTINCT FROM c.expected OR code NOT IN ('42501','P0001') THEN RAISE EXCEPTION 'Expected membership/role denial, got % (%) for %',msg,code,c.signature; END IF;
   END IF;
   pass:=pass+1;
  END LOOP;
 END LOOP;
 IF grant_count<>33 OR pass<>66 THEN RAISE EXCEPTION 'Unexpected coverage'; END IF;
 IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.prosecdef AND has_function_privilege('authenticated',p.oid,'execute'))<>grant_count THEN RAISE EXCEPTION 'Function inventory changed; review coverage';END IF;
 IF (SELECT payload FROM public.orbit_workspace WHERE id='main') IS DISTINCT FROM prior OR (SELECT revision FROM public.orbit_workspace WHERE id='main')<>prior_revision OR (SELECT jsonb_agg(to_jsonb(a) ORDER BY email) FROM public.orbit_allowed_emails a) IS DISTINCT FROM prior_memberships THEN RAISE EXCEPTION 'Legacy mutation detected';END IF;
END $test$;
ROLLBACK;
SELECT 'PASS: 33 anonymous grants denied, 33 sister-only executive legacy denials, 33 outsider legacy denials; legacy workspace and appointments preserved' AS result;
