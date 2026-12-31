-- ORBIT administrator password recovery: existing team authority and audit register.
begin;
create or replace function orbit_tenant_internal.password_recovery(p_subsidiary uuid,p_email text)
returns jsonb language plpgsql security definer set search_path to '' set lock_timeout to '5s' as $$
declare team jsonb; group_admin boolean; candidates jsonb; recipient jsonb; v_actor text; v_target text;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  -- Existing trusted authorization checks include active workspace and verified actor.
  team := orbit_tenant_internal.team_admin(p_subsidiary,'list','{}'::jsonb);
  group_admin := coalesce((team->>'super_admin')::boolean,false);
  v_actor := lower(auth.jwt()->>'email');
  select coalesce(jsonb_agg(jsonb_build_object('email',i.email,'display_name',i.display_name) order by i.display_name,i.email),'[]'::jsonb)
  into candidates
  from orbit_tenant_internal.identities i
  join auth.users u on u.id=i.auth_user_id and lower(u.email)=i.email and u.email_confirmed_at is not null
  where exists (
    select 1 from orbit_tenant_internal.memberships m
    join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id
    where m.email=i.email and m.active and (group_admin or m.subsidiary_id=p_subsidiary)
      and ((s.status='legacy' and s.name='NexPipo') or (s.status='active' and exists(select 1 from orbit_tenant_internal.workspace_snapshots w where w.subsidiary_id=s.id and w.activated_at is not null)))
  )
  and (group_admin or (
    i.email<>v_actor
    and not exists(select 1 from orbit_tenant_internal.super_admins sa where sa.email=i.email)
    and not exists(select 1 from orbit_tenant_internal.memberships m where m.email=i.email and m.active and (m.persona='admin' or m.executive_role in ('ceo','coo')))
  ));
  if p_email is null then return candidates; end if;
  if coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Authenticator verification required' using errcode='42501'; end if;
  v_target := lower(btrim(p_email));
  select x into recipient from jsonb_array_elements(candidates) x where x->>'email'=v_target;
  if recipient is null then raise exception 'Account is not eligible for password recovery' using errcode='42501'; end if;
  -- Serialize requests per actor and global recipient. Audit an authorized request, not link generation.
  perform pg_catalog.pg_advisory_xact_lock(92147,pg_catalog.hashtext(v_actor));
  perform pg_catalog.pg_advisory_xact_lock(92148,pg_catalog.hashtext(v_target));
  if exists(select 1 from orbit_tenant_internal.audit a where a.action='password_recovery_link_requested' and a.details->>'email'=v_target and a.recorded_at>now()-interval '2 minutes') then
    raise exception 'A recovery link request was recently made. Wait two minutes before retrying.' using errcode='P0001';
  end if;
  if (select count(*) from orbit_tenant_internal.audit a where a.action='password_recovery_link_requested' and a.actor=v_actor and a.recorded_at>now()-interval '1 hour')>=10 then
    raise exception 'Recovery request limit reached. Try again later.' using errcode='P0001';
  end if;
  if not orbit_tenant_internal.record_subsidiary_audit(v_actor,'password_recovery_link_requested',jsonb_build_object('subsidiary_id',p_subsidiary,'email',v_target,'actor_auth_uid',auth.uid(),'group_scope',group_admin)) then
    raise exception 'Unable to record recovery link request';
  end if;
  return recipient;
end $$;
create or replace function public.orbit_password_recovery_v1(p_subsidiary uuid,p_email text default null)
returns jsonb language sql security invoker set search_path to '' as $$
  select orbit_tenant_internal.password_recovery(p_subsidiary,p_email)
$$;
revoke all on function orbit_tenant_internal.password_recovery(uuid,text) from public,anon;
revoke all on function public.orbit_password_recovery_v1(uuid,text) from public,anon;
grant execute on function orbit_tenant_internal.password_recovery(uuid,text) to authenticated;
grant execute on function public.orbit_password_recovery_v1(uuid,text) to authenticated;
commit;
