-- Run inside transaction; temporary authority change rolled back.
BEGIN;
SELECT set_config('request.jwt.claims',(SELECT jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text FROM auth.users u JOIN public.orbit_allowed_emails e ON lower(u.email)=e.email WHERE e.is_active AND e.executive_role='ceo' LIMIT 1),true);
SET LOCAL ROLE authenticated;
DO $$ DECLARE p jsonb; BEGIN p:=public.foreward_group_overview_v1(); IF jsonb_array_length(p->'subsidiaries')<>1 OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p->'subsidiaries') q WHERE q->>'status'='legacy' AND q ? 'attention_activities' AND q ? 'awaiting_organisation') THEN RAISE EXCEPTION 'Legacy scope metrics missing or unauthorised subsidiary visible'; END IF; END $$;
RESET ROLE;
UPDATE orbit_tenant_internal.memberships m SET executive_role='ceo' FROM orbit_tenant_internal.identities i WHERE i.email=m.email AND i.auth_user_id=auth.uid() AND m.subsidiary_id='4ebdda68-9486-42c4-9db3-1668b2784820' AND m.active;
SET LOCAL ROLE authenticated;
DO $$ DECLARE p jsonb; BEGIN p:=public.foreward_group_overview_v1(); IF jsonb_array_length(p->'subsidiaries')<>2 OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p->'subsidiaries') q WHERE q->>'subsidiary_id'='4ebdda68-9486-42c4-9db3-1668b2784820' AND q ? 'attention_activities') THEN RAISE EXCEPTION 'Assigned PipoNex scope not returned'; END IF; END $$;
RESET ROLE;
ROLLBACK;