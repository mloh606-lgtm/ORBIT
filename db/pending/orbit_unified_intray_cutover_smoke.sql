-- Run only AFTER orbit_unified_intray_cutover.sql; all fixture mutations rolled back.
-- Requires existing NexPipo executive and PipoNex Ops admin access; uses JWT emulation.
-- Earlier orbit_unified_intray.sql and orbit_unified_intray_metadata.sql are superseded by the combined cutover.
-- The last check has no linked non-admin legacy account in the current environment; that checks missing identity instead.
BEGIN;
SELECT set_config('request.jwt.claims',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails e ON lower(u.email)=e.email WHERE e.is_active AND e.role='admin' AND e.executive_role in ('ceo','coo') AND e.member_slot IS NOT NULL LIMIT 1),true);
SET LOCAL ROLE authenticated;
INSERT INTO public.orbit_intray(title,description,start_date,due_date) VALUES ('Rollback In-tray smoke test','Not a live request',current_date,current_date);
DO $$ DECLARE rid uuid; actor_slot int; outcome text;
BEGIN
 SELECT id INTO STRICT rid FROM public.orbit_intray WHERE title='Rollback In-tray smoke test';
 SELECT member_slot INTO STRICT actor_slot FROM public.orbit_allowed_emails WHERE email=lower(auth.jwt()->>'email');
 outcome:=public.orbit_route_request(rid,actor_slot,null,null,'',current_date,current_date,'');
 IF outcome<>'Organised' OR NOT EXISTS(SELECT 1 FROM public.orbit_intray WHERE id=rid AND status='Organised' AND assigned_slot=actor_slot) THEN RAISE EXCEPTION 'Route not reflected'; END IF;
END $$;
INSERT INTO public.orbit_intray(title,description) VALUES ('Rollback agenda smoke test','[AGENDA Manual] test');
DO $$ DECLARE rid uuid; d uuid; payload jsonb; 
BEGIN
 SELECT id INTO STRICT rid FROM public.orbit_intray WHERE title='Rollback agenda smoke test';
 d:=public.orbit_record_meeting_decision(rid,date_trunc('week',now() at time zone 'Asia/Kuala_Lumpur')::date,'Rollback decision','Follow-up','Rollback follow-up',current_date+2,null::smallint);
 IF d IS NULL OR NOT EXISTS(SELECT 1 FROM public.orbit_intray WHERE title='Rollback follow-up') THEN RAISE EXCEPTION 'Agenda failed'; END IF;
 payload:=public.orbit_scoped_intray_v4('e572a86b-aba4-422f-b404-2d28f30eb324','list');
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'records') q WHERE q->>'id'=rid::text) THEN RAISE EXCEPTION 'Scoped list failed'; END IF;
END $$;
DO $$ DECLARE sub uuid:='e572a86b-aba4-422f-b404-2d28f30eb324'; rid uuid:=gen_random_uuid(); rid2 uuid:=gen_random_uuid(); payload jsonb; actor_slot int; revision bigint;
BEGIN
 SELECT member_slot INTO STRICT actor_slot FROM public.orbit_allowed_emails WHERE email=lower(auth.jwt()->>'email');
 payload:=public.orbit_scoped_intray_v4(sub,'drop',rid,null,null,jsonb_build_object('title','Rollback scoped route','description','Test'));
 SELECT w.revision INTO revision FROM public.orbit_workspace w WHERE id='main';
 payload:=public.orbit_scoped_intray_v4(sub,'route',rid,0,revision,jsonb_build_object('lead','m'||actor_slot,'start_date',current_date::text,'due_date',current_date::text));
 IF payload->>'activity_id' IS NULL OR NOT EXISTS(SELECT 1 FROM public.orbit_intray WHERE id=rid AND status='Organised') THEN RAISE EXCEPTION 'Scoped route failed'; END IF;
 payload:=public.orbit_scoped_intray_v4(sub,'drop',rid2,null,null,jsonb_build_object('title','Rollback scoped retirement','description','Test'));
 SELECT w.revision INTO revision FROM public.orbit_workspace w WHERE id='main';
 payload:=public.orbit_scoped_intray_v4(sub,'retire',rid2,0,revision,jsonb_build_object('reason','Rollback regression test only'));
 IF NOT EXISTS(SELECT 1 FROM public.orbit_intray WHERE id=rid2 AND status='Retired') THEN RAISE EXCEPTION 'Scoped retire failed'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN 
 IF (SELECT count(*) FROM orbit_tenant_internal.intray_requests WHERE title='Rollback In-tray smoke test' AND activity_id IS NOT NULL AND version=1)<>1 THEN RAISE EXCEPTION 'Canonical route not persisted'; END IF;
 IF EXISTS(SELECT 1 FROM public.orbit_intray_retired_storage) THEN RAISE EXCEPTION 'Legacy storage unexpectedly populated'; END IF;
END $$;
-- Cross-tenant seed only within rollback transaction.
INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,created_by) SELECT '4ebdda68-9486-42c4-9db3-1668b2784820',gen_random_uuid(),'Rollback PipoNex only',auth.uid();
SELECT set_config('orbit.test_revision',(SELECT revision::text FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id='4ebdda68-9486-42c4-9db3-1668b2784820'),true);
SET LOCAL ROLE authenticated;
DO $$ DECLARE p jsonb; q jsonb; rid uuid; r jsonb;
BEGIN
 IF EXISTS(SELECT 1 FROM public.orbit_intray WHERE title='Rollback PipoNex only') THEN RAISE EXCEPTION 'Cross-subsidiary leak'; END IF;
 p:=public.foreward_bootstrap_v1();
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p->'tray') x WHERE x->>'title'='Rollback agenda smoke test') THEN RAISE EXCEPTION 'FOREWARD bootstrap failed'; END IF;
 q:=public.orbit_scoped_intray_v4('4ebdda68-9486-42c4-9db3-1668b2784820','list');
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(q->'records') x WHERE x->>'title'='Rollback PipoNex only') OR EXISTS(SELECT 1 FROM jsonb_array_elements(q->'records') x WHERE x->>'title'='Rollback agenda smoke test') THEN RAISE EXCEPTION 'Active tenant isolation failed'; END IF;
 SELECT (x->>'id')::uuid INTO STRICT rid FROM jsonb_array_elements(q->'records') x WHERE x->>'title'='Rollback PipoNex only';
 BEGIN
  PERFORM public.orbit_scoped_intray_v4('4ebdda68-9486-42c4-9db3-1668b2784820','drop',gen_random_uuid(),null,null,jsonb_build_object('title','Forbidden'));
  RAISE EXCEPTION 'Missing authority accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 r:=public.orbit_scoped_intray_v4('4ebdda68-9486-42c4-9db3-1668b2784820','route',rid,0,current_setting('orbit.test_revision')::bigint,jsonb_build_object('lead','m1','start_date',current_date::text,'due_date',current_date::text));
 IF r->>'activity_id' IS NULL THEN RAISE EXCEPTION 'Active routing failed'; END IF;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails e ON lower(u.email)=e.email WHERE e.is_active AND e.role<>'admin' LIMIT 1),true);
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 BEGIN
  INSERT INTO public.orbit_intray(title) VALUES ('Unauthorized rollback fixture');
  RAISE EXCEPTION 'Unauthorized drop was accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
ROLLBACK;