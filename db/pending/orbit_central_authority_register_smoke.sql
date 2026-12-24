-- Rollback-only simulation of a second verified Super Admin.
BEGIN;
SELECT set_config('orbit.test_l1',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails a ON lower(u.email)=a.email WHERE a.is_active AND a.executive_role='ceo'),true);
SELECT set_config('orbit.test_l2',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails a ON lower(u.email)=a.email WHERE a.is_active AND a.executive_role='coo' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins s WHERE s.email=a.email) LIMIT 1),true);
SELECT set_config('request.jwt.claims',current_setting('orbit.test_l2'),true);
SET LOCAL ROLE authenticated;
DO $$ BEGIN BEGIN PERFORM public.orbit_executive_kit_v1('list'); RAISE EXCEPTION 'Non-Super Admin accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END; END $$;
RESET ROLE;
-- Emulate a second verified Super Admin using the linked L2 account; rollback restores the original appointments.
UPDATE orbit_tenant_internal.super_admins SET email=current_setting('orbit.test_l2')::jsonb->>'email' WHERE email<>current_setting('orbit.test_l1')::jsonb->>'email';
SET LOCAL ROLE authenticated;
DO $$ DECLARE sid uuid:='e572a86b-aba4-422f-b404-2d28f30eb324'; target text:=current_setting('orbit.test_l2')::jsonb->>'email'; root text:=current_setting('orbit.test_l1')::jsonb->>'email'; r jsonb; BEGIN
 r:=public.orbit_executive_kit_v1('list');
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'rows') x WHERE x->>'email'=target AND (x->>'editable')::boolean AND x->>'subsidiary_id'=sid::text) THEN RAISE EXCEPTION 'Super Admin editable assignment missing'; END IF;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r->'rows') x WHERE x->>'email'=root AND NOT(x->>'editable')::boolean AND x->>'subsidiary_id'=sid::text) THEN RAISE EXCEPTION 'Protected L1 editable'; END IF;
 PERFORM public.orbit_executive_kit_v1('set',sid,target,'coo','none');
 PERFORM public.orbit_executive_kit_v1('set',sid,target,'none','coo');
 BEGIN PERFORM public.orbit_executive_kit_v1('set',sid,root,'ceo','none'); RAISE EXCEPTION 'Protected L1 changed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
ROLLBACK;