create or replace function orbit_tenant_internal.reset_unused_registration(p_subsidiary uuid,p_email text)
returns jsonb language plpgsql set search_path to '' set lock_timeout to '5s' as $reset$
declare m orbit_tenant_internal.memberships%rowtype; r orbit_tenant_internal.onboarding_requests%rowtype; i orbit_tenant_internal.identities%rowtype; u auth.users%rowtype; mid text; actor text:=lower(auth.jwt()->>'email');
begin
 if auth.uid() is null or not exists(select 1 from auth.users a join orbit_tenant_internal.super_admins sa on sa.email=lower(a.email) join public.orbit_allowed_emails e on e.email=sa.email where a.id=auth.uid() and lower(a.email)=actor and a.email_confirmed_at is not null and e.is_active and e.role='admin') then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 if not exists(select 1 from orbit_tenant_internal.subsidiaries where id=p_subsidiary and status='active') or p_email=actor or exists(select 1 from orbit_tenant_internal.super_admins where email=p_email) then raise exception 'Protected account or unsupported workspace'; end if;
 select * into r from orbit_tenant_internal.onboarding_requests where subsidiary_id=p_subsidiary and email=p_email order by requested_at desc limit 1 for update;
 if not found then raise exception 'No registration to reset'; end if;
 select * into m from orbit_tenant_internal.memberships where subsidiary_id=p_subsidiary and email=p_email for update;
 if not found or m.executive_role is not null or m.member_slot is null then raise exception 'Protected assignment or invalid membership'; end if;
 select * into i from orbit_tenant_internal.identities where email=p_email for update;
 if not found or (i.auth_user_id is not null and i.auth_user_id<>r.auth_user_id) then raise exception 'Identity mismatch'; end if;
 select * into u from auth.users where id=r.auth_user_id and lower(email)=p_email for update;
 if not found or u.last_sign_in_at is not null or exists(select 1 from auth.sessions where user_id=u.id) then raise exception 'Account has been used or has changed. Suspend or remove workspace access instead.'; end if;
 if exists(select 1 from orbit_tenant_internal.memberships where email=p_email and subsidiary_id<>p_subsidiary) or exists(select 1 from public.orbit_allowed_emails where email=p_email) or exists(select 1 from orbit_tenant_internal.identities where auth_user_id=u.id and email<>p_email) then raise exception 'Shared account. Remove workspace access only.'; end if;
 if exists(select 1 from orbit_tenant_internal.onboarding_requests where email=p_email and (id<>r.id or auth_user_id<>u.id)) then raise exception 'Multiple registration records require review'; end if;
 if exists(select 1 from orbit_tenant_internal.audit a where lower(a.actor)=p_email) then raise exception 'Account has an operational audit history'; end if;
 mid:='m'||m.member_slot;
 perform 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary for update;
 if exists(select 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.workspace_history where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.operational_records where subsidiary_id=p_subsidiary and collection<>'members' and (body::text like '%'||to_jsonb(mid)::text||'%' or body::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.cookie_ledger cl where (cl.subsidiary_id=p_subsidiary and cl.member_id=mid) or cl.actor=u.id)
 or exists(select 1 from orbit_tenant_internal.cookie_state where subsidiary_id=p_subsidiary and member_id=mid)
 or exists(select 1 from orbit_tenant_internal.intray_requests where (subsidiary_id=p_subsidiary and assigned_slot=m.member_slot) or created_by=u.id or retired_by=u.id or attention_recipient=u.id)
 or exists(select 1 from orbit_tenant_internal.document_uploads where uploader=u.id or (subsidiary_id=p_subsidiary and slot=m.member_slot))
 or exists(select 1 from orbit_tenant_internal.capacity_baselines where updated_by=u.id)
 or exists(select 1 from orbit_tenant_internal.activity_leases where holder_uid=u.id)
 or exists(select 1 from storage.objects where owner_id=u.id::text)
 then raise exception 'Member has work, storage or historical references. Remove workspace access only.'; end if;
 -- Preserve the roster slot and persona, so a fresh invitation can be issued.
 update orbit_tenant_internal.memberships set active=false where subsidiary_id=p_subsidiary and email=p_email;
 update orbit_tenant_internal.identities set auth_user_id=null,official_full_name=null where email=p_email;
 delete from orbit_tenant_internal.onboarding_invites where subsidiary_id=p_subsidiary and email=p_email;
 delete from orbit_tenant_internal.onboarding_requests where id=r.id;
 delete from auth.users where id=u.id and last_sign_in_at is null;
 if not found then raise exception 'Account changed during reset'; end if;
 insert into orbit_tenant_internal.audit(actor,action,details) values(actor,'onboarding_reset',jsonb_build_object('subsidiary_id',p_subsidiary,'email',p_email,'request_id',r.id,'previous_status',r.status,'old_auth_user_id',u.id));
 return jsonb_build_object('saved',true,'registration_reset',true);
end
$reset$;
revoke all on function orbit_tenant_internal.reset_unused_registration(uuid,text) from public,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.team_admin(p_subsidiary uuid, p_action text, p_details jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
declare actor text; target text:=lower(btrim(p_details->>'email')); s record; super boolean; old_role text; old_persona text; old_active boolean; next_active boolean; new_role text:=p_details->>'persona'; display text:=btrim(p_details->>'display_name'); uid uuid; slot smallint; wp jsonb; existing boolean; members jsonb;
begin
 select lower(u.email) into actor from auth.users u where u.id=auth.uid() and u.email_confirmed_at is not null and lower(u.email)=lower(auth.jwt()->>'email');
 if actor is null then raise exception 'Verified administrator required' using errcode='42501'; end if;
 select * into s from orbit_tenant_internal.subsidiaries where id=p_subsidiary for update;
 if not found or s.status not in ('legacy','active') then raise exception 'Live workspace required' using errcode='42501'; end if;
 if s.status='active' and not exists(select 1 from orbit_tenant_internal.workspace_snapshots w where w.subsidiary_id=s.id and w.activated_at is not null) then raise exception 'Workspace not activated' using errcode='42501'; end if;
 super:=exists(select 1 from orbit_tenant_internal.super_admins sa join public.orbit_allowed_emails a on a.email=sa.email where sa.email=actor and a.is_active and a.role='admin')
 and (select count(*) from orbit_tenant_internal.super_admins sa join public.orbit_allowed_emails a on a.email=sa.email where a.is_active and a.role='admin')=2;
 if not super and not exists(select 1 from orbit_tenant_internal.authorized_workspaces() w where w.subsidiary_id=s.id and w.persona='admin') then raise exception 'Administrator required for this workspace' using errcode='42501'; end if;
 if p_action='reset_registration' then
 if not super then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 return orbit_tenant_internal.reset_unused_registration(s.id,target);
 end if;
 if p_action='list' then
 select coalesce(jsonb_agg(to_jsonb(x)||jsonb_build_object('reset_candidate',super and s.status='active' and not x.protected and exists(select 1 from orbit_tenant_internal.onboarding_requests r join auth.users u on u.id=r.auth_user_id and lower(u.email)=x.email where r.subsidiary_id=s.id and r.email=x.email and u.last_sign_in_at is null),'removed',not x.active and coalesce((select a.action from orbit_tenant_internal.audit a where a.details->>'subsidiary_id'=s.id::text and a.details->>'email'=x.email and a.action in ('team_remove','team_reinstate','team_suspend','team_add','membership_remove','membership_reinstate','membership_suspend','onboarding_reset') order by a.recorded_at desc,a.id desc limit 1),'') in ('team_remove','membership_remove')) order by x.display_name,x.email),'[]'::jsonb) into members from (
 select a.email,coalesce(nullif(a.display_name,''),a.email) display_name,a.role persona,a.is_active active,a.member_slot,a.executive_role,
 exists(select 1 from auth.users u where lower(u.email)=a.email and u.email_confirmed_at is not null) verified,
 (a.email=actor or a.executive_role='ceo' or exists(select 1 from orbit_tenant_internal.super_admins z where z.email=a.email) or (not super and (a.role='admin' or a.executive_role='coo'))) protected
 from public.orbit_allowed_emails a where s.status='legacy'
 union all
 select m.email,i.display_name,m.persona,m.active,m.member_slot,coalesce(m.executive_role,'none'),
 exists(select 1 from auth.users u where u.id=i.auth_user_id and lower(u.email)=m.email and u.email_confirmed_at is not null),
 (m.email=actor or coalesce(m.executive_role='ceo',false) or exists(select 1 from orbit_tenant_internal.super_admins z where z.email=m.email) or (not super and (m.persona='admin' or coalesce(m.executive_role='coo',false))))
 from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where s.status='active' and m.subsidiary_id=s.id
 ) x;
 return jsonb_build_object('id',s.id,'name',s.name,'status',s.status,'super_admin',super,'members',members);
 end if;
 if p_action not in ('add','persona','suspend','reinstate','remove') or p_action is null or target is null or length(target)>254 or target !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' then raise exception 'Invalid membership request'; end if;
 if target=actor or exists(select 1 from orbit_tenant_internal.super_admins z where z.email=target) then raise exception 'Protected administrator account' using errcode='42501'; end if;
 if s.status='legacy' then
 lock table public.orbit_allowed_emails in share row exclusive mode;
 select a.role,a.executive_role,a.is_active,a.member_slot into old_persona,old_role,old_active,slot from public.orbit_allowed_emails a where a.email=target for update;
 else
 select m.persona,coalesce(m.executive_role,'none'),m.active,m.member_slot into old_persona,old_role,old_active,slot from orbit_tenant_internal.memberships m where m.subsidiary_id=s.id and m.email=target for update;
 end if;
 existing:=found;
 if p_action in ('add','persona') and (new_role is null or new_role not in ('member','observer','lead','pm','admin') or (new_role='admin' and not super)) then raise exception 'Invalid or restricted persona' using errcode='42501'; end if;
 if p_action='add' then
 if existing then raise exception 'Membership already exists; use Manage'; end if;
 if length(coalesce(display,'')) not between 1 and 80 then raise exception 'Display name required'; end if;
 if s.status='legacy' then
 select payload into wp from public.orbit_workspace where id='main' for update;
 select k::smallint into slot from generate_series(1,32767) k where not exists(select 1 from public.orbit_allowed_emails a where a.member_slot=k) and not exists(select 1 from jsonb_array_elements(wp->'members') x where x->>'id'='m'||k) order by k limit 1;
 if slot is null then raise exception 'No safe member slot available'; end if;
 select u.id into uid from auth.users u where lower(u.email)=target and u.email_confirmed_at is not null;
 if uid is null and new_role='admin' then raise exception 'Existing verified account required for administrator appointment'; end if;
 perform public.orbit_manage_member(target,slot,new_role,display,uid is not null);
 insert into orbit_tenant_internal.identities(email,display_name,auth_user_id) values(target,display,uid) on conflict(email) do nothing;
 if uid is not null then
 update orbit_tenant_internal.identities set auth_user_id=uid where email=target and auth_user_id is null;
 if not exists(select 1 from orbit_tenant_internal.identities i where i.email=target and i.auth_user_id=uid) then raise exception 'Identity link conflict'; end if;
 end if;
 insert into orbit_tenant_internal.memberships(subsidiary_id,email,persona,active,member_slot) values(s.id,target,new_role,uid is not null,slot);
 else
 select payload into wp from orbit_tenant_internal.workspace_snapshots where subsidiary_id=s.id for update;
 select k::smallint into slot from generate_series(1,32767) k where not exists(select 1 from orbit_tenant_internal.memberships m where m.subsidiary_id=s.id and m.member_slot=k) and not exists(select 1 from jsonb_array_elements(wp->'members') x where x->>'id'='m'||k) order by k limit 1;
 if slot is null then raise exception 'No safe member slot available'; end if;
 select u.id into uid from auth.users u where lower(u.email)=target and u.email_confirmed_at is not null;
 insert into orbit_tenant_internal.identities(email,display_name,auth_user_id) values(target,display,uid) on conflict(email) do nothing;
 if uid is not null then
 update orbit_tenant_internal.identities i set auth_user_id=uid where i.email=target and i.auth_user_id is null;
 if not exists(select 1 from orbit_tenant_internal.identities i where i.email=target and i.auth_user_id=uid) then raise exception 'Identity link conflict'; end if;
 end if;
 insert into orbit_tenant_internal.memberships(subsidiary_id,email,persona,active,member_slot) values(s.id,target,new_role,uid is not null,slot);
 end if;
 else
 if not existing or old_active is distinct from (p_details->>'expected_active')::boolean or old_persona is distinct from p_details->>'expected_persona' or old_role is distinct from p_details->>'expected_authority' then raise exception 'Membership changed; refresh' using errcode='40001'; end if;
 if old_role='ceo' or (not super and (old_persona='admin' or old_role='coo')) then raise exception 'Protected assignment; Group Super Admin required' using errcode='42501'; end if;
 if p_action='persona' and old_role<>'none' and new_role<>'admin' then raise exception 'Revoke Assigned Authority first'; end if;
 next_active:=case when p_action='persona' then old_active else p_action='reinstate' end;
 if old_persona='admin' and old_active and (not next_active or (p_action='persona' and new_role<>'admin')) then
 if s.status='legacy' and not exists(select 1 from public.orbit_allowed_emails a join auth.users u on lower(u.email)=a.email and u.email_confirmed_at is not null where a.email<>target and a.role='admin' and a.is_active) then raise exception 'Cannot remove last verified administrator'; end if;
 if s.status='active' and not exists(select 1 from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) join auth.users u on u.id=i.auth_user_id and lower(u.email)=m.email and u.email_confirmed_at is not null where m.subsidiary_id=s.id and m.email<>target and m.persona='admin' and m.active) then raise exception 'Cannot remove last verified administrator'; end if;
 end if;
 if s.status='legacy' then
 update public.orbit_allowed_emails set role=case when p_action='persona' then new_role else role end,is_active=next_active,executive_role=case when p_action='remove' then 'none' else executive_role end where email=target;
 else
 if p_action='reinstate' then
 select u.id into uid from auth.users u where lower(u.email)=target and u.email_confirmed_at is not null;
 if uid is null or slot is null then raise exception 'Verified sign-in and member slot required'; end if;
 update orbit_tenant_internal.identities i set auth_user_id=uid where i.email=target and i.auth_user_id is null;
 if not exists(select 1 from orbit_tenant_internal.identities i where i.email=target and i.auth_user_id=uid) then raise exception 'Identity link conflict'; end if;
 end if;
 update orbit_tenant_internal.memberships set persona=case when p_action='persona' then new_role else persona end,active=next_active,executive_role=case when p_action='remove' then null else executive_role end where subsidiary_id=s.id and email=target;
 end if;
 end if;
 insert into orbit_tenant_internal.audit(actor,action,details) values(actor,'team_'||p_action,jsonb_build_object('subsidiary_id',s.id,'email',target,'previous_persona',old_persona,'previous_active',old_active,'persona',new_role));
 return jsonb_build_object('saved',true);
end $function$
;
