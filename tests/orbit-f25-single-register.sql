DO $test$
DECLARE sid uuid; uid uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid(); em text:='orbit-f25-view-'||uid||'@example.invalid'; other_email text:='orbit-f25-view-'||outsider||'@example.invalid'; before_profile jsonb; archived jsonb; rowdata jsonb; n bigint; checks int:=0;
BEGIN
 SELECT id,organisation_profile INTO STRICT sid,before_profile FROM orbit_tenant_internal.subsidiaries WHERE name='NexPipo' AND status='legacy';
 SELECT to_jsonb(o)-'id' INTO archived FROM orbit_tenant_internal.organisation_legacy_archive o WHERE o.id;
 IF archived IS DISTINCT FROM before_profile THEN RAISE EXCEPTION 'Original configuration not preserved'; END IF; checks:=checks+1;
 IF (SELECT relkind FROM pg_class WHERE oid='public.orbit_organisation'::regclass)<>'v' THEN RAISE EXCEPTION 'Old settings table still active'; END IF; checks:=checks+1;
 IF has_table_privilege('authenticated','orbit_tenant_internal.organisation_legacy_archive','SELECT') OR has_any_column_privilege('authenticated','orbit_tenant_internal.organisation_legacy_archive','UPDATE') OR has_table_privilege('anon','public.orbit_organisation','SELECT') THEN RAISE EXCEPTION 'Archive or anonymous grant leak'; END IF; checks:=checks+1;
 BEGIN
  INSERT INTO auth.users(id,email,email_confirmed_at,role,aud) VALUES(uid,em,now(),'authenticated','authenticated'),(outsider,other_email,now(),'authenticated','authenticated');
  INSERT INTO orbit_tenant_internal.identities(email,display_name,auth_user_id) VALUES(em,'F25 Synthetic Legacy Admin',uid),(other_email,'F25 Synthetic Outsider',outsider);
  INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona) VALUES(sid,em,'admin');
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',uid,'email',em,'role','authenticated')::text,true);
  SET LOCAL ROLE authenticated;
  SELECT to_jsonb(v)-'id' INTO rowdata FROM public.orbit_organisation v WHERE id;
  IF rowdata IS DISTINCT FROM before_profile THEN RAISE EXCEPTION 'Old client read mismatch'; END IF; checks:=checks+1;
  UPDATE public.orbit_organisation SET business_type='F25 temporary test' WHERE id AND revision=(before_profile->>'revision')::bigint RETURNING revision INTO n;
  IF n<>(before_profile->>'revision')::bigint+1 THEN RAISE EXCEPTION 'Old client update failed'; END IF; checks:=checks+1;
  IF public.orbit_organisation_settings_v1(sid)->>'business_type'<>'F25 temporary test' THEN RAISE EXCEPTION 'Canonical write not immediate'; END IF; checks:=checks+1;
  UPDATE public.orbit_organisation SET business_type='stale edit' WHERE id AND revision=(before_profile->>'revision')::bigint;
  IF FOUND THEN RAISE EXCEPTION 'Old client stale update succeeded'; END IF; checks:=checks+1;
  BEGIN UPDATE public.orbit_organisation SET revision=999 WHERE id; RAISE EXCEPTION 'Revision update allowed'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',outsider,'email',other_email,'role','authenticated')::text,true);
  BEGIN PERFORM 1 FROM public.orbit_organisation; RAISE EXCEPTION 'Unauthorized legacy view read accepted'; EXCEPTION WHEN insufficient_privilege THEN checks:=checks+1; END;
  RESET ROLE;
  IF (SELECT to_jsonb(o)-'id' FROM orbit_tenant_internal.organisation_legacy_archive o WHERE o.id) IS DISTINCT FROM archived THEN RAISE EXCEPTION 'Archive was modified'; END IF; checks:=checks+1;
  RAISE EXCEPTION 'rollback fixture' USING ERRCODE='ZX001';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;
 END;
 IF EXISTS(SELECT 1 FROM auth.users WHERE id IN(uid,outsider)) OR (SELECT organisation_profile FROM orbit_tenant_internal.subsidiaries WHERE id=sid) IS DISTINCT FROM before_profile THEN RAISE EXCEPTION 'Fixture persisted'; END IF; checks:=checks+1;
 IF checks<>11 THEN RAISE EXCEPTION 'Expected eleven checks; got %',checks; END IF;
END $test$;
SELECT '11 single-register and legacy-client checks passed' result;