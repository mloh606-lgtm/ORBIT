-- Run after installing the scoped Team migration; all fixtures are rolled back.
begin;
select set_config('request.jwt.claims',(select jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text from auth.users u join orbit_tenant_internal.super_admins s on lower(u.email)=s.email where u.email_confirmed_at is not null limit 1),true);
select set_config('orbit.test.local',(select jsonb_build_object('sub',u.id,'email',u.email,'role','authenticated')::text from auth.users u join public.orbit_allowed_emails a on lower(u.email)=a.email where u.email_confirmed_at is not null and not exists(select 1 from orbit_tenant_internal.super_admins s where s.email=a.email) and not exists(select 1 from orbit_tenant_internal.memberships m where m.email=a.email and m.subsidiary_id='4ebdda68-9486-42c4-9db3-1668b2784820') limit 1),true);
update public.orbit_allowed_emails set role='member',executive_role='none' where email=current_setting('orbit.test.local',true)::jsonb->>'email';
set local role authenticated;
do $test$
declare a uuid:='4ebdda68-9486-42c4-9db3-1668b2784820'; l uuid:='e572a86b-aba4-422f-b404-2d28f30eb324'; t text:=current_setting('orbit.test.local',true)::jsonb->>'email'; r jsonb; t2 text:='orbit-test-'||gen_random_uuid()||'@example.invalid';
begin
if t is null then raise exception 'No eligible verified identity fixture'; end if;
perform public.orbit_team_admin_v1(a,'add',jsonb_build_object('email',t,'display_name','Rollback verified','persona','member'));
perform public.orbit_team_admin_v1(a,'suspend',jsonb_build_object('email',t,'expected_active',true,'expected_persona','member','expected_authority','none'));
perform public.orbit_team_admin_v1(a,'reinstate',jsonb_build_object('email',t,'expected_active',false,'expected_persona','member','expected_authority','none'));
perform public.orbit_team_admin_v1(a,'persona',jsonb_build_object('email',t,'persona','admin','expected_active',true,'expected_persona','member','expected_authority','none'));
perform public.orbit_team_admin_v1(l,'add',jsonb_build_object('email',t2,'display_name','Rollback test','persona','member'));
perform public.orbit_team_admin_v1(l,'remove',jsonb_build_object('email',t2,'expected_active',true,'expected_persona','member','expected_authority','none'));
perform set_config('request.jwt.claims',current_setting('orbit.test.local'),true);
r:=public.orbit_team_admin_v1(a,'list','{}');if r->>'super_admin'<>'false' then raise exception 'Local scope incorrect';end if;
begin perform public.orbit_team_admin_v1(l,'list','{}');raise exception 'Cross-company access allowed';exception when insufficient_privilege then null;end;
begin perform public.orbit_team_admin_v1(a,'add',jsonb_build_object('email',t2,'display_name','Test','persona','admin'));raise exception 'Admin promotion allowed';exception when insufficient_privilege then null;end;
begin perform public.orbit_team_admin_v1('d47db903-1ffc-43ce-adad-4e1b15892479','list','{}');raise exception 'Draft allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $priv$ begin if has_function_privilege('authenticated','public.orbit_manage_member(text,smallint,text,text,boolean)','execute') or has_function_privilege('authenticated','public.orbit_remove_member(text)','execute') or has_function_privilege('anon','public.orbit_team_admin_v1(uuid,text,jsonb)','execute') then raise exception 'Unexpected public privilege';end if;end $priv$;
select 'PASS: verified add, suspend, reinstate, promote, legacy add/remove, local access, escalation denial' as result;
rollback;