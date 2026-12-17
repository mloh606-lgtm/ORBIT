alter table public.orbit_allowed_emails add column executive_role text not null default 'none'
 check (executive_role in ('none','ceo','coo'));
create unique index orbit_one_ceo on public.orbit_allowed_emails (executive_role) where executive_role='ceo';
-- Executive assignments are private account data. Provision the initial CEO through the database administrator, then use the CEO-only designation RPC.
CREATE OR REPLACE FUNCTION public.orbit_executive_nudge(p_activity text, p_kind text, p_message text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot into slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin' and executive_role in ('ceo','coo');
if auth.uid() is null or slot is null then raise exception 'CEO or COO authorisation required' using errcode='42501'; end if;
if p_kind is null or p_kind not in ('Update','Verify','Focus') or length(btrim(coalesce(p_message,''))) not between 1 and 2000 then raise exception 'Invalid nudge'; end if;
select * into w from public.orbit_workspace where id='main' for update;
select v,ord-1 into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as x(v,ord) where v->>'id'=p_activity;
if a is null then raise exception 'Activity unavailable'; end if;
if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is closed; use formal verification instead'; end if;
recipient=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
if not exists(select 1 from public.orbit_allowed_emails where 'm'||member_slot=recipient and is_active) then raise exception 'No active accountable person'; end if;
if exists(select 1 from jsonb_array_elements(coalesce(a->'nudges','[]'::jsonb)) v where v->>'to'=recipient and (coalesce(v->>'seen','false')='false' or (v->>'at')::timestamptz>stamp-interval '24 hours')) then raise exception 'A nudge is pending or was sent within 24 hours'; end if;
nid=gen_random_uuid()::text;
n=jsonb_build_object('id',nid,'to',recipient,'from','m'||slot,'at',stamp,'availableAt',stamp,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source','FOREWARD');
perform public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'nudges'],coalesce(a->'nudges','[]'::jsonb)||jsonb_build_array(n)));
return nid;
end;$function$
;
create function public.orbit_executive_authorisations()
returns table(member_slot smallint,display_name text,role text,is_active boolean,executive_role text,can_send_nudge boolean,can_designate boolean)
language plpgsql security definer set search_path=''
as $$
declare can_manage boolean;
begin
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails a where a.email=lower(auth.jwt()->>'email') and a.is_active and a.role='admin') then
  raise exception 'Administrator required' using errcode='42501';
 end if;
 select exists(select 1 from public.orbit_allowed_emails a where a.email=lower(auth.jwt()->>'email') and a.is_active and a.role='admin' and a.executive_role='ceo') into can_manage;
 return query select a.member_slot,a.display_name,a.role,a.is_active,a.executive_role,
 (a.is_active and a.role='admin' and a.executive_role in ('ceo','coo')),can_manage
 from public.orbit_allowed_emails a order by a.member_slot;
end $$;
create function public.orbit_set_executive_role(p_member_slot smallint,p_executive_role text)
returns void language plpgsql security definer set search_path=''
as $$
begin
 lock table public.orbit_allowed_emails in share row exclusive mode;
 if auth.uid() is null or not exists(select 1 from public.orbit_allowed_emails a where a.email=lower(auth.jwt()->>'email') and a.is_active and a.role='admin' and a.executive_role='ceo') then
  raise exception 'Only the CEO can assign executive designation' using errcode='42501';
 end if;
 if p_executive_role is null or p_executive_role not in ('none','coo') then raise exception 'Select COO or No executive designation'; end if;
 update public.orbit_allowed_emails a set executive_role=p_executive_role
 where a.member_slot=p_member_slot and a.executive_role<>'ceo'
 and (p_executive_role='none' or (a.is_active and a.role='admin'));
 if not found then raise exception 'Select an eligible active administrator; CEO designation cannot be altered here'; end if;
end $$;
revoke all on function public.orbit_executive_authorisations() from public,anon,authenticated;
grant execute on function public.orbit_executive_authorisations() to authenticated;
revoke all on function public.orbit_set_executive_role(smallint,text) from public,anon,authenticated;
grant execute on function public.orbit_set_executive_role(smallint,text) to authenticated;
revoke execute on function public.orbit_executive_nudge(text,text,text) from public,anon;
grant execute on function public.orbit_executive_nudge(text,text,text) to authenticated;
create function orbit_private.guard_foreward_nudge() returns trigger
language plpgsql set search_path=''
as $$
begin
 if auth.uid() is null or new.payload is not distinct from old.payload then return new; end if;
 if exists(select 1 from public.orbit_allowed_emails a where a.email=lower(auth.jwt()->>'email') and a.is_active and a.role='admin' and a.executive_role in ('ceo','coo')) then return new; end if;
 if exists (
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance'] from
 jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 except all
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance'] from
 jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'CEO or COO authorisation required for Foreward nudges' using errcode='42501'; end if;
 return new;
end $$;
revoke all on function orbit_private.guard_foreward_nudge() from public,anon,authenticated;
create trigger orbit_foreward_nudge_guard before update of payload on public.orbit_workspace
for each row execute function orbit_private.guard_foreward_nudge();
