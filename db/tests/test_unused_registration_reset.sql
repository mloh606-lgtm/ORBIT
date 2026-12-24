-- Run both fixtures as project database administrator; fixtures roll back internally.
do $test$
declare a record; sid uuid; e text:='orbit-uat-'||gen_random_uuid()||'@example.invalid'; uid uuid:=gen_random_uuid(); rid uuid:=gen_random_uuid(); sl smallint; result jsonb;
begin
 select u.id,u.email into a from auth.users u join orbit_tenant_internal.super_admins s on s.email=lower(u.email) join public.orbit_allowed_emails l on l.email=s.email where l.is_active and l.role='admin' and u.email_confirmed_at is not null limit 1;
 select id into sid from orbit_tenant_internal.subsidiaries where status='active' order by created_at limit 1;
 select k::smallint into sl from generate_series(10000,11000) k where not exists(select 1 from orbit_tenant_internal.memberships where subsidiary_id=sid and member_slot=k) limit 1;
 if a.id is null or sid is null or sl is null then raise exception 'Missing test prerequisites'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a.id,'email',a.email,'role','authenticated')::text,true);
 begin
 insert into orbit_tenant_internal.identities(email,display_name) values(e,'Reset fixture');
 insert into orbit_tenant_internal.memberships(subsidiary_id,email,persona,active,member_slot) values(sid,e,'member',false,sl);
 insert into orbit_tenant_internal.onboarding_invites(subsidiary_id,email,token_hash,issued_by,expires_at,consumed_at) values(sid,e,encode(extensions.gen_random_bytes(32),'hex'),a.id,now()+interval '1 day',now());
 insert into auth.users(id,email,email_confirmed_at,created_at,updated_at) values(uid,e,now(),now(),now());
 insert into orbit_tenant_internal.onboarding_requests(id,subsidiary_id,email,auth_user_id,status,submitted_full_name,submitted_display_name) values(rid,sid,e,uid,'pending','Reset Test Fixture','Reset Fixture');
 result:=public.orbit_team_admin_v1(sid,'reset_registration',jsonb_build_object('email',e));
 if result->>'registration_reset'<>'true' or exists(select 1 from auth.users where id=uid) or exists(select 1 from orbit_tenant_internal.onboarding_requests where id=rid) or exists(select 1 from orbit_tenant_internal.onboarding_invites where email=e) or not exists(select 1 from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.email=e and not m.active and i.auth_user_id is null) then raise exception 'Reset invariant failed';end if;
 -- Verify a fresh invite can be issued.
 if length(public.orbit_issue_onboarding_invite_v1(sid,e))<>64 then raise exception 'Fresh invite failed';end if;
 raise exception using errcode='P9999',message='fixture rollback';
 exception when sqlstate 'P9999' then null;
 end;
end $test$;
do $test$
declare a record; sid uuid; e text:='orbit-uat-'||gen_random_uuid()||'@example.invalid'; uid uuid:=gen_random_uuid(); rid uuid:=gen_random_uuid(); sl smallint; result jsonb;
begin
 select u.id,u.email into a from auth.users u join orbit_tenant_internal.super_admins s on s.email=lower(u.email) join public.orbit_allowed_emails l on l.email=s.email where l.is_active and l.role='admin' and u.email_confirmed_at is not null limit 1;
 select id into sid from orbit_tenant_internal.subsidiaries where status='active' order by created_at limit 1;
 select k::smallint into sl from generate_series(10000,11000) k where not exists(select 1 from orbit_tenant_internal.memberships where subsidiary_id=sid and member_slot=k) limit 1;
 if a.id is null or sid is null or sl is null then raise exception 'Missing test prerequisites'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a.id,'email',a.email,'role','authenticated')::text,true);
 begin
 insert into orbit_tenant_internal.identities(email,display_name) values(e,'Reset fixture');
 insert into orbit_tenant_internal.memberships(subsidiary_id,email,persona,active,member_slot) values(sid,e,'member',false,sl);
 insert into orbit_tenant_internal.onboarding_invites(subsidiary_id,email,token_hash,issued_by,expires_at,consumed_at) values(sid,e,encode(extensions.gen_random_bytes(32),'hex'),a.id,now()+interval '1 day',now());
 insert into auth.users(id,email,email_confirmed_at,created_at,updated_at) values(uid,e,now(),now(),now());
 insert into orbit_tenant_internal.onboarding_requests(id,subsidiary_id,email,auth_user_id,status,submitted_full_name,submitted_display_name) values(rid,sid,e,uid,'pending','Reset Test Fixture','Reset Fixture');
 perform public.orbit_decide_onboarding_v1(rid,true,true);
 update auth.users set last_sign_in_at=now() where id=uid;
 begin
 perform public.orbit_team_admin_v1(sid,'reset_registration',jsonb_build_object('email',e));
 raise exception 'Used account was reset';
 exception when raise_exception then if sqlerrm not like 'Account has been used%' then raise; end if; end;
 update auth.users set last_sign_in_at=null where id=uid;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',uid,'email',e,'role','authenticated')::text,true);
 begin
 perform public.orbit_team_admin_v1(sid,'reset_registration',jsonb_build_object('email',e));
 raise exception 'Non-superadmin was allowed to reset';
 exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a.id,'email',a.email,'role','authenticated')::text,true);
 result:=public.orbit_team_admin_v1(sid,'reset_registration',jsonb_build_object('email',e));
 if result->>'registration_reset'<>'true' or exists(select 1 from auth.users where id=uid) or exists(select 1 from orbit_tenant_internal.onboarding_requests where id=rid) or exists(select 1 from orbit_tenant_internal.onboarding_invites where email=e) or not exists(select 1 from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.email=e and not m.active and i.auth_user_id is null) then raise exception 'Reset invariant failed';end if;
 -- Verify a fresh invite can be issued.
 if length(public.orbit_issue_onboarding_invite_v1(sid,e))<>64 then raise exception 'Fresh invite failed';end if;
 raise exception using errcode='P9999',message='fixture rollback';
 exception when sqlstate 'P9999' then null;
 end;
end $test$;

do $test$
declare a record; sid uuid; e text:='orbit-uat-'||gen_random_uuid()||'@example.invalid'; uid uuid:=gen_random_uuid(); rid uuid:=gen_random_uuid(); sl smallint; result jsonb; other_sid uuid;
begin
 select u.id,u.email into a from auth.users u join orbit_tenant_internal.super_admins s on s.email=lower(u.email) join public.orbit_allowed_emails l on l.email=s.email where l.is_active and l.role='admin' and u.email_confirmed_at is not null limit 1;
 select id into sid from orbit_tenant_internal.subsidiaries where status='active' order by created_at limit 1;
 select k::smallint into sl from generate_series(10000,11000) k where not exists(select 1 from orbit_tenant_internal.memberships where subsidiary_id=sid and member_slot=k) limit 1;
 if a.id is null or sid is null or sl is null then raise exception 'Missing test prerequisites'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a.id,'email',a.email,'role','authenticated')::text,true);
 begin
 insert into orbit_tenant_internal.identities(email,display_name) values(e,'Reset fixture');
 insert into orbit_tenant_internal.memberships(subsidiary_id,email,persona,active,member_slot) values(sid,e,'member',false,sl);
 insert into orbit_tenant_internal.onboarding_invites(subsidiary_id,email,token_hash,issued_by,expires_at,consumed_at) values(sid,e,encode(extensions.gen_random_bytes(32),'hex'),a.id,now()+interval '1 day',now());
 insert into auth.users(id,email,email_confirmed_at,created_at,updated_at) values(uid,e,now(),now(),now());
 insert into orbit_tenant_internal.onboarding_requests(id,subsidiary_id,email,auth_user_id,status,submitted_full_name,submitted_display_name) values(rid,sid,e,uid,'pending','Reset Test Fixture','Reset Fixture');
 select id into other_sid from orbit_tenant_internal.subsidiaries where id<>sid limit 1;
 if other_sid is null then raise exception 'No secondary workspace fixture'; end if;
 insert into orbit_tenant_internal.memberships(subsidiary_id,email,persona,active) values(other_sid,e,'member',false);
 begin
 perform public.orbit_team_admin_v1(sid,'reset_registration',jsonb_build_object('email',e));
 raise exception 'Shared account was reset';
 exception when raise_exception then if sqlerrm not like 'Shared account%' or sqlerrm='Shared account was reset' then raise; end if; end;
 delete from orbit_tenant_internal.memberships where subsidiary_id=other_sid and email=e;
 result:=public.orbit_team_admin_v1(sid,'reset_registration',jsonb_build_object('email',e));
 if result->>'registration_reset'<>'true' or exists(select 1 from auth.users where id=uid) or exists(select 1 from orbit_tenant_internal.onboarding_requests where id=rid) or exists(select 1 from orbit_tenant_internal.onboarding_invites where email=e) or not exists(select 1 from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.email=e and not m.active and i.auth_user_id is null) then raise exception 'Reset invariant failed';end if;
 -- Verify a fresh invite can be issued.
 if length(public.orbit_issue_onboarding_invite_v1(sid,e))<>64 then raise exception 'Fresh invite failed';end if;
 raise exception using errcode='P9999',message='fixture rollback';
 exception when sqlstate 'P9999' then null;
 end;
end $test$;
