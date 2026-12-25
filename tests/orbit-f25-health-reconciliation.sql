DO $test$
DECLARE sid uuid:=gen_random_uuid(); other uuid:=gen_random_uuid(); uid uuid:=gen_random_uuid(); em text:='orbit-f25-health-'||uid||'@example.invalid'; req uuid:=gen_random_uuid(); missing uuid:=gen_random_uuid(); health jsonb; rv bigint; ts timestamptz; v bigint; checks int:=0; legacy uuid;
BEGIN
 BEGIN
  INSERT INTO orbit_tenant_internal.subsidiaries(id,name,status) VALUES(sid,'F25 Health A','draft'),(other,'F25 Health B','draft');
  INSERT INTO auth.users(id,email,email_confirmed_at,role,aud) VALUES(uid,em,now(),'authenticated','authenticated');
  INSERT INTO orbit_tenant_internal.identities(email,display_name,auth_user_id) VALUES(em,'F25 Health Fixture',uid);
  INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,member_slot) VALUES(sid,em,'admin',1);
  UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(payload,'{activities}',jsonb_build_array(jsonb_build_object('id','f25-health-task','sourceIntrayId',req::text,'title','F25 synthetic task','date','2026-12-25','ownerId','m1','createdBy','m1','status','Planned','type','To-do','storyPoints',2,'progress',0))),revision=revision+1 WHERE subsidiary_id=sid;
  INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,status,activity_id,created_by,created_at,updated_at,version) VALUES
   (sid,req,'Synthetic linked request','','In-tray',NULL,uid,now(),now(),1),
   (sid,missing,'Synthetic orphaned request','','Organised','f25-missing-activity',uid,now(),now(),1);
  UPDATE orbit_tenant_internal.subsidiaries SET status='active' WHERE id IN(sid,other);
  UPDATE orbit_tenant_internal.workspace_snapshots SET activated_at=now() WHERE subsidiary_id IN(sid,other);
  SELECT revision INTO rv FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=sid;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',uid,'email',em,'role','authenticated')::text,true);
  SET LOCAL ROLE authenticated;
  SELECT public.orbit_workspace_health_v1(sid) INTO health;
  IF health->>'subsidiary_id'<>sid::text OR (health->>'revision')::bigint<>rv OR health->>'activities'<>'1' OR jsonb_array_length(health->'exceptions')<>2 THEN RAISE EXCEPTION 'Health report mismatch: %',health; END IF; checks:=checks+1;
  IF health->'recovery' IS NULL OR health->'recovery'='null' THEN RAISE EXCEPTION 'Recovery health missing'; END IF; checks:=checks+1;
  SELECT (x->>'updated_at')::timestamptz,(x->>'version')::bigint INTO ts,v FROM jsonb_array_elements(health->'exceptions') x WHERE x->>'id'=req::text;
  BEGIN PERFORM public.orbit_reconcile_request_v1(sid,req,'complete_routing','Synthetic rollback test',rv+1,ts,v); RAISE EXCEPTION 'Stale workspace accepted'; EXCEPTION WHEN serialization_failure THEN checks:=checks+1; END;
  BEGIN PERFORM public.orbit_reconcile_request_v1(sid,req,'complete_routing','Synthetic rollback test',rv,ts,v+1); RAISE EXCEPTION 'Stale request accepted'; EXCEPTION WHEN serialization_failure THEN checks:=checks+1; END;
  PERFORM public.orbit_reconcile_request_v1(sid,req,'complete_routing','Synthetic rollback test',rv,ts,v);
  SELECT public.orbit_workspace_health_v1(sid) INTO health;
  IF jsonb_array_length(health->'exceptions')<>1 OR health->>'activities'<>'1' OR health->>'pending'<>'0' THEN RAISE EXCEPTION 'Completion altered activities or failed'; END IF; checks:=checks+1;
  SELECT (x->>'updated_at')::timestamptz,(x->>'version')::bigint INTO ts,v FROM jsonb_array_elements(health->'exceptions') x WHERE x->>'id'=missing::text;
  PERFORM public.orbit_reconcile_request_v1(sid,missing,'reopen_request','Synthetic rollback test',rv,ts,v);
  SELECT public.orbit_workspace_health_v1(sid) INTO health;
  IF jsonb_array_length(health->'exceptions')<>0 OR health->>'activities'<>'1' OR health->>'pending'<>'1' OR jsonb_array_length(health->'history')<>2 THEN RAISE EXCEPTION 'Reopen or central audit failed'; END IF; checks:=checks+1;
  BEGIN PERFORM public.orbit_workspace_health_v1(other); RAISE EXCEPTION 'Cross subsidiary health accepted'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  BEGIN PERFORM public.orbit_reconcile_request_v1(other,req,'complete_routing','Synthetic rollback test',rv,ts,v); RAISE EXCEPTION 'Cross subsidiary repair accepted'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  RESET ROLE;
  IF (SELECT status FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=sid AND id=req)<>'Organised' OR (SELECT activity_id FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=sid AND id=req)<>'f25-health-task' OR (SELECT status FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=sid AND id=missing)<>'In-tray' OR (SELECT activity_id FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=sid AND id=missing) IS NOT NULL THEN RAISE EXCEPTION 'Relationships not repaired'; END IF; checks:=checks+1;
  IF (SELECT count(*) FROM orbit_tenant_internal.audit WHERE action='intray_reconciliation' AND details->>'subsidiary_id'=sid::text)<>2 THEN RAISE EXCEPTION 'Audit count wrong'; END IF; checks:=checks+1;
  RAISE EXCEPTION 'rollback fixture' USING ERRCODE='ZX001';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;
 END;
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id IN(sid,other)) OR EXISTS(SELECT 1 FROM auth.users WHERE id=uid) THEN RAISE EXCEPTION 'Fixture persisted'; END IF; checks:=checks+1;
 IF checks<>11 THEN RAISE EXCEPTION 'Expected 11 checks got %',checks; END IF;
END $test$;
SELECT '11 universal health and reconciliation checks passed' result;