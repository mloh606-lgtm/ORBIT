-- Rollback-only test using linked member slots 1 and 3 in NexPipo.
BEGIN;
SELECT set_config('orbit.test_sender',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails e ON lower(u.email)=e.email WHERE e.member_slot=3 AND e.is_active LIMIT 1),true);
SELECT set_config('orbit.test_receiver',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails e ON lower(u.email)=e.email WHERE e.member_slot=1 AND e.is_active LIMIT 1),true);
SELECT set_config('orbit.test_attention_id',gen_random_uuid()::text,true);
UPDATE public.orbit_allowed_emails SET role='member',executive_role='none' WHERE member_slot=3 AND is_active;
UPDATE public.orbit_workspace SET payload=jsonb_set(payload,'{activities}',(payload->'activities')||jsonb_build_array(jsonb_build_object('id','attention_rollback_fixture','title','Rollback attention fixture','ownerId','m3','createdBy','m3','status','Planned','stage','To do','date',current_date::text)))  ,revision=revision+1,updated_at=now() WHERE id='main';
SELECT set_config('request.jwt.claims',current_setting('orbit.test_sender'),true);
SET LOCAL ROLE authenticated;
DO $$ DECLARE sid uuid:='e572a86b-aba4-422f-b404-2d28f30eb324'; rid uuid:=current_setting('orbit.test_attention_id')::uuid; recipient uuid:=(current_setting('orbit.test_receiver')::jsonb->>'sub')::uuid; f jsonb; r jsonb;
BEGIN
 f:=jsonb_build_object('activity_id','attention_rollback_fixture','recipient',recipient,'reason','decision','message','Rollback test only');
 r:=public.orbit_attention_v1(sid,'submit',rid,f);
 IF r->>'id'<>rid::text THEN RAISE EXCEPTION 'Submission failed'; END IF;
 r:=public.orbit_attention_v1(sid,'submit',gen_random_uuid(),f);
 IF r->>'id'<>rid::text THEN RAISE EXCEPTION 'Duplicate prevention failed'; END IF;
 r:=public.orbit_attention_v1(sid,'list');
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'records') q WHERE q->>'id'=rid::text AND (q->>'sent')::boolean) THEN RAISE EXCEPTION 'Sent history missing'; END IF;
 IF EXISTS(SELECT 1 FROM public.orbit_intray WHERE id=rid) THEN RAISE EXCEPTION 'Ordinary In-tray contamination'; END IF;
 BEGIN PERFORM public.orbit_attention_v1(sid,'acknowledge',rid,'{"version":0}'); RAISE EXCEPTION 'Sender acknowledged own item'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.orbit_attention_v1('4ebdda68-9486-42c4-9db3-1668b2784820','submit',gen_random_uuid(),f); RAISE EXCEPTION 'Cross-subsidiary submission accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims',current_setting('orbit.test_receiver'),true);
SET LOCAL ROLE authenticated;
DO $$ DECLARE sid uuid:='e572a86b-aba4-422f-b404-2d28f30eb324'; rid uuid:=current_setting('orbit.test_attention_id')::uuid; r jsonb;
BEGIN
 r:=public.foreward_bootstrap_v1()->'attention';
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'records') q WHERE q->>'id'=rid::text AND q->>'attention_acknowledged_at' IS NULL) THEN RAISE EXCEPTION 'Recipient unread missing'; END IF;
 r:=public.orbit_attention_v1(sid,'acknowledge',rid,'{"version":0}');
 IF r->>'version'<>'1' THEN RAISE EXCEPTION 'Ack failed'; END IF;
 r:=public.orbit_attention_v1(sid,'resolve',rid,'{"version":1,"response":"Approved (rollback fixture)"}');
 IF NOT (r->>'resolved')::boolean THEN RAISE EXCEPTION 'Resolution failed'; END IF;
 r:=public.orbit_attention_v1(NULL,'overview');
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(r->'records') q WHERE q->>'id'=rid::text) THEN RAISE EXCEPTION 'Resolved still unread'; END IF;
END $$;
DO $$ DECLARE sid uuid:='4ebdda68-9486-42c4-9db3-1668b2784820'; rec uuid:=(current_setting('orbit.test_sender')::jsonb->>'sub')::uuid; r jsonb;
BEGIN
 r:=public.orbit_attention_v1(sid,'list');
 IF jsonb_array_length(r->'recipients')<>0 THEN RAISE EXCEPTION 'Unexpected PipoNex authority'; END IF;
 BEGIN PERFORM public.orbit_attention_v1(sid,'submit',gen_random_uuid(),jsonb_build_object('activity_id','attention_rollback_fixture','recipient',rec,'reason','decision','message','Boundary test')); RAISE EXCEPTION 'Cross-company recipient accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims',current_setting('orbit.test_sender'),true);
SET LOCAL ROLE authenticated;
DO $$ DECLARE r jsonb; BEGIN r:=public.orbit_attention_v1('e572a86b-aba4-422f-b404-2d28f30eb324','list'); IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'records') q WHERE q->>'id'=current_setting('orbit.test_attention_id') AND q->>'attention_response'='Approved (rollback fixture)') THEN RAISE EXCEPTION 'Sender response missing'; END IF; END $$;
RESET ROLE;
ROLLBACK;