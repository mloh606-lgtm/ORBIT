DO $test$
DECLARE sid uuid; uid uuid:=gen_random_uuid(); em text:='orbit-f25-legacyhealth-'||uid||'@example.invalid'; result jsonb; before_rev bigint; before_count bigint; checks int:=0;
BEGIN
 SELECT id INTO STRICT sid FROM orbit_tenant_internal.subsidiaries WHERE status='legacy' AND name='NexPipo';
 SELECT revision,jsonb_array_length(payload->'activities') INTO before_rev,before_count FROM public.orbit_workspace WHERE id='main';
 BEGIN
  INSERT INTO auth.users(id,email,email_confirmed_at,role,aud) VALUES(uid,em,now(),'authenticated','authenticated');
  INSERT INTO orbit_tenant_internal.identities(email,display_name,auth_user_id) VALUES(em,'F25 Legacy Health Fixture',uid);
  INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,member_slot) VALUES(sid,em,'admin',32760);
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',uid,'email',em,'role','authenticated')::text,true);
  SET LOCAL ROLE authenticated;
  SELECT public.orbit_system_health() INTO result;
  IF result->>'subsidiary_id'<>sid::text OR (result->>'revision')::bigint<>before_rev OR (result->>'activities')::bigint<>before_count THEN RAISE EXCEPTION 'Legacy health differs from workspace'; END IF; checks:=checks+1;
  IF result->'exceptions' IS NULL OR result->'history' IS NULL THEN RAISE EXCEPTION 'Missing health fields'; END IF; checks:=checks+1;
  BEGIN PERFORM public.orbit_recording_settings(); RAISE EXCEPTION 'Ordinary workspace admin read group settings'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  BEGIN PERFORM public.orbit_recording_storage(); RAISE EXCEPTION 'Ordinary workspace admin read group storage'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  BEGIN PERFORM public.orbit_recording_history(NULL,1); RAISE EXCEPTION 'Ordinary workspace admin read group history'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  BEGIN PERFORM public.orbit_recording_prune(); RAISE EXCEPTION 'Ordinary workspace admin prune group history'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  RESET ROLE;
  RAISE EXCEPTION 'rollback fixture' USING ERRCODE='ZX001';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;
 END;
 IF EXISTS(SELECT 1 FROM auth.users WHERE id=uid) OR (SELECT revision FROM public.orbit_workspace WHERE id='main')<>before_rev THEN RAISE EXCEPTION 'Fixture persisted'; END IF; checks:=checks+1;
 IF checks<>7 THEN RAISE EXCEPTION 'Expected 7 checks, got %',checks; END IF;
END $test$;
SELECT '7 NexPipo health and group-authority checks passed' result;