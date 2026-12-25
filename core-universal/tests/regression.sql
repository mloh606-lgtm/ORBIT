-- Run after installation in a disposable transaction. No production fixtures required.
DO $regression$
DECLARE u uuid:='00000000-0000-4000-8000-000000000001'; v uuid:='00000000-0000-4000-8000-000000000002'; t timestamptz:='2026-12-26 10:00+08'; a jsonb; b jsonb; e jsonb;
BEGIN
IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='orbit_core')<>32 THEN RAISE EXCEPTION 'Function inventory mismatch'; END IF;
IF EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='orbit_core' AND (p.prosecdef OR p.prosrc ~ '(orbit_tenant_internal|orbit_activity_internal|orbit_edit_internal|orbit_private|orbit_internal|auth|public)\.')) THEN RAISE EXCEPTION 'Unsafe dependency'; END IF;
a:=jsonb_build_object('id','a','ownerId',u::text,'createdBy',v::text,'status','Planned','date','2026-12-30');
IF orbit_core.participant(a,u) IS DISTINCT FROM true OR orbit_core.can_choreograph_activity('observer',u,u,a) IS DISTINCT FROM false THEN RAISE EXCEPTION 'Identity rules'; END IF;
IF orbit_core.valid_choreography_move(ARRAY['a','b'],ARRAY['b','a'],'a') IS DISTINCT FROM true THEN RAISE EXCEPTION 'Move'; END IF;
IF orbit_core.choreography_ranked_queue(jsonb_build_array(a),u::text,'2026-12-30',true) IS DISTINCT FROM ARRAY['a'] THEN RAISE EXCEPTION 'Queue'; END IF;
e:=orbit_core.build_activity_nudge(a,v,u,'Focus','test',false,null,t,'Asia/Kuala_Lumpur');
b:=a||jsonb_build_object('nudges',jsonb_build_array(e));
IF orbit_core.nudge_standard_blocked(b->'nudges',u,t) IS DISTINCT FROM true THEN RAISE EXCEPTION 'Nudge safeguard'; END IF;
BEGIN PERFORM orbit_core.simple_nudge_acknowledgement(b,v,e->>'id',t); RAISE EXCEPTION 'Wrong recipient allowed' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
b:=orbit_core.simple_nudge_acknowledgement(b,u,e->>'id',t);
IF b#>>'{nudges,0,ackAt}' IS NULL THEN RAISE EXCEPTION 'Acknowledgement'; END IF;
b:=a||jsonb_build_object('status','Done','completion',jsonb_build_object('by',u::text));
PERFORM orbit_core.validate_completion_actor(a,b,u);
BEGIN PERFORM orbit_core.validate_completion_actor(a,b,v); RAISE EXCEPTION 'Wrong owner allowed' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
BEGIN PERFORM orbit_core.validate_recovery_activity_history(jsonb_build_object('activities',jsonb_build_array(a)),'{"activities":[]}'); RAISE EXCEPTION 'Removal allowed' USING ERRCODE='XX000'; EXCEPTION WHEN raise_exception THEN NULL; END;
b:=orbit_core.leading_trail_transition(a,'member',u,u,'planned','2026-12-27','2026-12-26','2026-12-26','test');
IF b->'planDate'->>u::text IS DISTINCT FROM '2026-12-27' THEN RAISE EXCEPTION 'Trail'; END IF;
IF orbit_core.valid_capacity_baseline(0,30,20,0) IS DISTINCT FROM true OR orbit_core.valid_capacity_baseline(0,366,20,0) IS DISTINCT FROM false THEN RAISE EXCEPTION 'Capacity'; END IF;
IF (SELECT cookie_quarters FROM orbit_core.cookie_activity_condition(a,t,'Asia/Kuala_Lumpur')) IS DISTINCT FROM 4 THEN RAISE EXCEPTION 'Condition'; END IF;
IF EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='orbit_core' AND (has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('authenticated',p.oid,'EXECUTE'))) THEN RAISE EXCEPTION 'Client execution exposed'; END IF;
b:=orbit_core.complete_activity(a,u,'test',t,gen_random_uuid());
IF b->>'status' IS DISTINCT FROM 'Done' THEN RAISE EXCEPTION 'Completion builder'; END IF;
e:=orbit_core.reopen_completed_activity(b,v,t,gen_random_uuid(),NULL);
IF e->>'status' IS DISTINCT FROM 'Planned' OR e->'completion' IS DISTINCT FROM b->'completion' THEN RAISE EXCEPTION 'Reopening'; END IF;
BEGIN PERFORM orbit_core.reopen_completed_activity(b,u,t,gen_random_uuid(),NULL); RAISE EXCEPTION 'Wrong creator allowed' USING ERRCODE='XX000'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $regression$;
SELECT 'passed' AS regression_status;
