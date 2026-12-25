DO $test$
DECLARE sid uuid:=gen_random_uuid(); uid uuid:=gen_random_uuid(); em text:='orbit-f25-finalcurrency-'||uid||'@example.invalid'; profile jsonb; candidate jsonb; saved jsonb; checks int:=0;
BEGIN
 BEGIN
  INSERT INTO orbit_tenant_internal.subsidiaries(id,name,status) VALUES(sid,'F25 Final Currency','draft');
  INSERT INTO auth.users(id,email,email_confirmed_at,role,aud) VALUES(uid,em,now(),'authenticated','authenticated');
  INSERT INTO orbit_tenant_internal.identities(email,display_name,auth_user_id) VALUES(em,'F25 Currency Fixture',uid);
  INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,member_slot) VALUES(sid,em,'admin',1);
  UPDATE orbit_tenant_internal.subsidiaries SET status='active' WHERE id=sid;
  UPDATE orbit_tenant_internal.workspace_snapshots SET activated_at=now() WHERE subsidiary_id=sid;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',uid,'email',em,'role','authenticated')::text,true);
  profile:=public.orbit_organisation_settings_v1(sid);
  candidate:=jsonb_set(profile-ARRAY['subsidiary_id','revision','updated_at'],'{base_currency}','"USD"');
  saved:=public.orbit_organisation_settings_v1(sid,'save',1,candidate);
  IF saved->>'base_currency'<>'USD' OR saved->>'revision'<>'2' THEN RAISE EXCEPTION 'Empty currency update failed'; END IF; checks:=checks+1;
  UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(payload,'{customers}','[{"id":"f25_test_customer","name":"Synthetic Customer","opportunities":[{"id":"f25_test_opp","estimatedValue":100}]}]'::jsonb),revision=revision+1 WHERE subsidiary_id=sid;
  BEGIN
   PERFORM public.orbit_organisation_settings_v1(sid,'save',2,jsonb_set(candidate,'{base_currency}','"SGD"'));
   RAISE EXCEPTION 'Currency protection failed';
  EXCEPTION WHEN raise_exception THEN
   IF SQLERRM NOT LIKE 'Base currency cannot change%' THEN RAISE; END IF; checks:=checks+1;
  END;
  IF public.orbit_organisation_settings_v1(sid)->>'base_currency'<>'USD' THEN RAISE EXCEPTION 'Currency was changed'; END IF; checks:=checks+1;
  RAISE EXCEPTION 'rollback fixture' USING ERRCODE='ZX001';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;
 END;
 IF EXISTS(SELECT 1 FROM auth.users WHERE id=uid) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=sid) THEN RAISE EXCEPTION 'Fixture persisted'; END IF; checks:=checks+1;
 IF checks<>4 THEN RAISE EXCEPTION 'Expected 4 checks got %',checks; END IF;
END $test$;
SELECT '4 final canonical currency checks passed' result;