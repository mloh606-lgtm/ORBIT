BEGIN;
DO $test$
DECLARE e text;u uuid;s uuid;l uuid;r jsonb;blocked boolean;old jsonb;rev bigint;
BEGIN
 SELECT sa.email,au.id INTO e,u FROM orbit_tenant_internal.super_admins sa JOIN auth.users au ON lower(au.email)=sa.email AND au.email_confirmed_at IS NOT NULL JOIN public.orbit_allowed_emails a ON a.email=sa.email AND a.is_active AND a.role='admin' LIMIT 1;
 IF u IS NULL THEN RAISE EXCEPTION 'Verified Super Admin fixture unavailable';END IF;
 SELECT id INTO l FROM orbit_tenant_internal.subsidiaries WHERE status='legacy';
 SELECT payload,revision INTO old,rev FROM public.orbit_workspace WHERE id='main';
 INSERT INTO orbit_tenant_internal.subsidiaries(name) VALUES('Setup fixture '||gen_random_uuid()) RETURNING id INTO s;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'email',e,'role','authenticated')::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 r:=public.orbit_subsidiary_setup_v1('get',s);IF r->>'revision'<>'0' OR r->>'activation_allowed'<>'false' THEN RAISE EXCEPTION 'Initial setup';END IF;
 r:=public.orbit_subsidiary_setup_v1('save',s,0,2,'Executive setup plan');IF r->>'revision'<>'1' OR r->>'step'<>'2' THEN RAISE EXCEPTION 'Draft save';END IF;
 r:=public.orbit_subsidiary_setup_v1('get',s);IF r->'answers'->>'2'<>'Executive setup plan' THEN RAISE EXCEPTION 'Resume';END IF;
 blocked:=false;BEGIN PERFORM public.orbit_subsidiary_setup_v1('save',s,0,3,'Stale');EXCEPTION WHEN serialization_failure THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'Stale save';END IF;
 blocked:=false;BEGIN PERFORM public.orbit_subsidiary_setup_v1('activate',s);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'Activation bypass';END IF;
 blocked:=false;BEGIN PERFORM public.orbit_subsidiary_setup_v1('save',l,0,1,'Legacy');EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'Legacy change';END IF;
 PERFORM public.orbit_subsidiary_registry('membership',jsonb_build_object('subsidiary_id',s,'email',e,'display_name','Fixture','persona','admin','executive_role','ceo','active',true));
 r:=public.orbit_subsidiary_setup_v1('bind',s,null,null,null,e,1);IF r->'members'->0->>'slot'<>'1' THEN RAISE EXCEPTION 'Binding';END IF;
 blocked:=false;BEGIN PERFORM public.orbit_subsidiary_setup_v1('bind',s,null,null,null,e,2);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'Slot reassignment';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',e,'role','authenticated')::text,true);
 blocked:=false;BEGIN PERFORM public.orbit_subsidiary_setup_v1('get',s);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'Identity bypass';END IF;
 EXECUTE 'RESET ROLE';
 IF (SELECT status FROM orbit_tenant_internal.subsidiaries WHERE id=s)<>'draft' OR (SELECT payload FROM public.orbit_workspace WHERE id='main') IS DISTINCT FROM old OR (SELECT revision FROM public.orbit_workspace WHERE id='main')<>rev THEN RAISE EXCEPTION 'Unexpected live mutation';END IF;
 IF has_table_privilege('authenticated','orbit_tenant_internal.setup_drafts','update') OR has_function_privilege('anon','public.orbit_subsidiary_setup_v1(text,uuid,bigint,integer,text,text,integer)','execute') THEN RAISE EXCEPTION 'Direct grant';END IF;
END $test$;
ROLLBACK;
SELECT 'PASS verified Super Admin, save/resume, stale save, activation and legacy denial, verified binding, slot immutability, identity denial' AS result;
