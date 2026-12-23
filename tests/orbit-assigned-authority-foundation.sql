DO $test$
DECLARE u record;s record;p text;expected boolean;actual boolean;checks int:=0;
BEGIN
 IF has_table_privilege('anon','orbit_tenant_internal.assigned_authority','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('authenticated','orbit_tenant_internal.assigned_authority','SELECT,INSERT,UPDATE,DELETE')
 OR has_function_privilege('anon','orbit_tenant_internal.has_assigned_authority(uuid,text)','EXECUTE')
 OR has_function_privilege('authenticated','orbit_tenant_internal.has_assigned_authority(uuid,text)','EXECUTE') THEN
 RAISE EXCEPTION 'Direct authority access granted';END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='orbit_tenant_internal.assigned_authority'::regclass) THEN RAISE EXCEPTION 'RLS missing';END IF;
 FOR u IN SELECT DISTINCT au.id,lower(au.email) email FROM auth.users au WHERE au.email_confirmed_at IS NOT NULL AND (EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower(au.email) AND a.is_active) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=au.id)) LOOP
 PERFORM set_config('request.jwt.claim.sub',u.id::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text,true);
 FOR s IN SELECT id,status FROM orbit_tenant_internal.subsidiaries LOOP
 FOREACH p IN ARRAY ARRAY['foreward','executive_nudge','nudge_override','intray_submit'] LOOP
 SELECT EXISTS(SELECT 1 FROM orbit_tenant_internal.assigned_authority g WHERE g.subsidiary_id=s.id AND g.auth_user_id=u.id AND g.email=u.email AND g.authority=p)
 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=s.id AND a.persona='admin' AND a.status IN ('legacy','active')) INTO expected;
 actual:=orbit_tenant_internal.has_assigned_authority(s.id,p);
 IF actual IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Authority mismatch';END IF;
 IF s.status='draft' AND actual THEN RAISE EXCEPTION 'Draft authority leak';END IF;
 checks:=checks+1;
 END LOOP;END LOOP;
 END LOOP;
 PERFORM set_config('request.jwt.claim.sub','',true);
 PERFORM set_config('request.jwt.claims','{}',true);
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries anonymous_scope WHERE orbit_tenant_internal.has_assigned_authority(anonymous_scope.id,'foreward')) THEN RAISE EXCEPTION 'Unauthenticated authority leak';END IF;
 IF checks=0 THEN RAISE EXCEPTION 'No identities tested';END IF;
 RAISE NOTICE 'PASS % user/scope/authority checks',checks;
END $test$;
SELECT count(DISTINCT u.id)* (SELECT count(*) FROM orbit_tenant_internal.subsidiaries)*4 AS verified_scope_permission_checks FROM auth.users u WHERE u.email_confirmed_at IS NOT NULL AND (EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower(u.email) AND a.is_active) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=u.id));