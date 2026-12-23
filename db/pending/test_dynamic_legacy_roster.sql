BEGIN;
DO $test$
DECLARE e text; u uuid; w jsonb; rev bigint; sid uuid; testemail text:='roster-test-'||gen_random_uuid()||'@example.invalid'; blocked boolean; slot smallint:=7;
BEGIN
 SELECT a.email,x.id INTO e,u FROM public.orbit_allowed_emails a JOIN auth.users x ON lower(x.email)=a.email WHERE a.role='admin' AND a.is_active AND a.executive_role='ceo' LIMIT 1;
 IF u IS NULL THEN RAISE EXCEPTION 'Test requires verified CEO'; END IF;
 SELECT payload,revision INTO w,rev FROM public.orbit_workspace WHERE id='main';
 WHILE EXISTS(SELECT 1 FROM jsonb_array_elements(w->'members') x WHERE x->>'id'='m'||slot) OR EXISTS(SELECT 1 FROM public.orbit_allowed_emails WHERE member_slot=slot) LOOP slot:=slot+1;END LOOP;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'email',e,'role','authenticated')::text,true);
 PERFORM public.orbit_manage_member(testemail,slot,'member','Temporary roster test',true);
 IF NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails WHERE email=testemail AND member_slot=slot) OR NOT EXISTS(SELECT 1 FROM public.orbit_workspace ww CROSS JOIN LATERAL jsonb_array_elements(ww.payload->'members') x WHERE ww.id='main' AND x->>'id'='m'||slot AND ww.revision=rev+1) THEN RAISE EXCEPTION 'Dynamic legacy provisioning failed'; END IF;
 IF (SELECT payload-'members' FROM public.orbit_workspace WHERE id='main') IS DISTINCT FROM w-'members' THEN RAISE EXCEPTION 'Roster provision changed unrelated data'; END IF;
 PERFORM public.orbit_cookie_adjust('m'||slot,1,'Test rollback',false);
 IF NOT EXISTS(SELECT 1 FROM public.orbit_cookie_ledger WHERE member_id='m'||slot AND reason='Test rollback') THEN RAISE EXCEPTION 'Dynamic cookie adjustment failed';END IF;
 blocked:=false; BEGIN UPDATE public.orbit_workspace SET payload=w,revision=rev+2 WHERE id='main';EXCEPTION WHEN OTHERS THEN blocked:=true;END;
 IF NOT blocked THEN RAISE EXCEPTION 'Stale roster truncation allowed';END IF;
 IF has_function_privilege('anon','public.orbit_manage_member(text,smallint,text,text,boolean)','EXECUTE') THEN RAISE EXCEPTION 'Anon grant';END IF;
 SELECT id INTO sid FROM orbit_tenant_internal.subsidiaries WHERE status='legacy'; IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=sid AND status='legacy') THEN RAISE EXCEPTION 'Legacy scope lost';END IF;
END $test$;

ROLLBACK;
SELECT 'PASS legacy high-slot provision, cookie, stale roster and records' AS result;
