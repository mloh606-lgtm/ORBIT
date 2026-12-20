-- Activity updates: durable event records, private receipts, no Nudge cooldown or cookie changes.
create schema if not exists orbit_activity_internal;
revoke all on schema orbit_activity_internal from public, anon, authenticated;
grant usage on schema orbit_activity_internal to authenticated;

create table orbit_activity_internal.events (
 id uuid primary key default gen_random_uuid(),
 activity_id text not null,
 kind text not null check (kind in ('Progress update','Issue','Clarification','Reply','Activity created','Assignment changed','Work started','Status changed','Deadline changed','Checklist updated','Completion submitted','Returned for further work')),
 actor_slot text,
 actor_name text not null,
 body text not null default '',
 created_at timestamptz not null default now(),
 source_key text,
 unique(activity_id,source_key)
);
create index orbit_activity_events_activity on orbit_activity_internal.events(activity_id,created_at desc,id);
create table orbit_activity_internal.receipts (
 event_id uuid not null references orbit_activity_internal.events(id),
 recipient_email text not null,
 recipient_name text not null,
 acknowledged_at timestamptz,
 primary key(event_id,recipient_email)
);
create index orbit_activity_receipts_inbox on orbit_activity_internal.receipts(recipient_email,event_id) where acknowledged_at is null;
alter table orbit_activity_internal.events enable row level security;
alter table orbit_activity_internal.receipts enable row level security;
revoke all on all tables in schema orbit_activity_internal from public,anon,authenticated;

create function orbit_activity_internal.active_member()
returns public.orbit_allowed_emails language plpgsql stable security definer set search_path='' as $$
declare m public.orbit_allowed_emails;
begin
 if auth.uid() is null then raise exception 'ORBIT_ACCESS_DENIED' using errcode='42501'; end if;
 select * into m from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active;
 if m.member_slot is null then raise exception 'ORBIT_ACCESS_DENIED' using errcode='42501'; end if;
 return m;
end $$;

create function orbit_activity_internal.participant(a jsonb, s text)
returns boolean language sql immutable set search_path='' as $$
 select coalesce(s in (a->>'createdBy',a->>'ownerId',a->>'coLeadId'),false)
$$;

create function orbit_activity_internal.emit(a jsonb, k text, s text, b text, notify boolean, sk text default null, event_time timestamptz default now(), event_id uuid default gen_random_uuid())
returns uuid language plpgsql security definer set search_path='' as $$
declare eid uuid; actor text;
begin
 select coalesce(nullif(display_name,''),'Member '||member_slot) into actor from public.orbit_allowed_emails where 'm'||member_slot=s;
 insert into orbit_activity_internal.events(id,activity_id,kind,actor_slot,actor_name,body,created_at,source_key)
 values(event_id,a->>'id',k,s,coalesce(actor,'System'),left(coalesce(b,''),2000),event_time,sk)
 on conflict do nothing returning id into eid;
 if eid is null then return null; end if;
 if notify then
  insert into orbit_activity_internal.receipts(event_id,recipient_email,recipient_name)
  select eid,m.email,coalesce(nullif(m.display_name,''),'Member '||m.member_slot)
  from public.orbit_allowed_emails m
  where m.is_active and 'm'||m.member_slot is distinct from s
  and (case when s=a->>'createdBy' then 'm'||m.member_slot in (a->>'ownerId',a->>'coLeadId') else 'm'||m.member_slot=a->>'createdBy' end);
 end if;
 return eid;
end $$;

create function orbit_activity_internal.send_update(p_activity text,p_kind text,p_body text,p_request uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare m public.orbit_allowed_emails; a jsonb; s text; existing orbit_activity_internal.events;
begin
 m:=orbit_activity_internal.active_member(); s:='m'||m.member_slot;
 if p_request is null or p_kind is null or p_kind not in ('Progress update','Issue','Clarification','Reply') or length(btrim(coalesce(p_body,''))) not between 1 and 2000 then raise exception 'Enter an update (1–2000 characters)'; end if;
 -- Lock the workspace row to serialize permission checks with assignments.
 select v into a from public.orbit_workspace w cross join lateral jsonb_array_elements(w.payload->'activities') v where w.id='main' and v->>'id'=p_activity for share of w;
 if a is null or not orbit_activity_internal.participant(a,s) then raise exception 'Activity access denied' using errcode='42501'; end if;
 select * into existing from orbit_activity_internal.events where id=p_request;
 if existing.id is not null then
  if existing.activity_id=p_activity and existing.actor_slot=s and existing.kind=p_kind and existing.body=btrim(p_body) then return p_request; end if;
  raise exception 'Update identifier already used';
 end if;
 if lower(coalesce(a->>'status','')) in ('cancelled','canceled','archived') then raise exception 'Activity is cancelled or archived'; end if;
 return orbit_activity_internal.emit(a,p_kind,s,btrim(p_body),true,null,now(),p_request);
end $$;

create function orbit_activity_internal.feed(p_activity text default null,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m public.orbit_allowed_emails; s text; result jsonb; a jsonb;
begin
 m:=orbit_activity_internal.active_member(); s:='m'||m.member_slot;
 if p_activity is not null then
  select v into a from public.orbit_workspace w cross join lateral jsonb_array_elements(w.payload->'activities') v where w.id='main' and v->>'id'=p_activity;
  if a is null or not orbit_activity_internal.participant(a,s) then raise exception 'Activity access denied' using errcode='42501'; end if;
 end if;
 select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc,q.id desc),'[]'::jsonb) into result from (
  select e.id,e.activity_id,e.kind,e.actor_slot,e.actor_name,e.body,e.created_at,e.source_key,
    (r.event_id is not null and r.acknowledged_at is null) as unread,
    (select coalesce(jsonb_agg(jsonb_build_object('name',rr.recipient_name,'acknowledged_at',rr.acknowledged_at) order by rr.recipient_name),'[]'::jsonb) from orbit_activity_internal.receipts rr where rr.event_id=e.id) as receipts
  from orbit_activity_internal.events e
  left join orbit_activity_internal.receipts r on r.event_id=e.id and r.recipient_email=m.email
  where (p_activity is not null and e.activity_id=p_activity)
     or (p_activity is null and r.event_id is not null and r.acknowledged_at is null and exists(
       select 1 from public.orbit_workspace w cross join lateral jsonb_array_elements(w.payload->'activities') v
       where w.id='main' and v->>'id'=e.activity_id and orbit_activity_internal.participant(v,s)))
  order by e.created_at desc,e.id desc
  limit (case when p_activity is null then null else 100 end)
  offset (case when p_activity is null then 0 else greatest(coalesce(p_offset,0),0) end)
 ) q;
 return result;
end $$;

create function orbit_activity_internal.ack(p_event uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare m public.orbit_allowed_emails; eid uuid;
begin
 m:=orbit_activity_internal.active_member();
 update orbit_activity_internal.receipts r set acknowledged_at=coalesce(r.acknowledged_at,now())
 from orbit_activity_internal.events e
 where r.event_id=e.id and e.id=p_event and r.recipient_email=m.email
 and exists(select 1 from public.orbit_workspace w cross join lateral jsonb_array_elements(w.payload->'activities') v
 where w.id='main' and v->>'id'=e.activity_id and orbit_activity_internal.participant(v,'m'||m.member_slot))
 returning r.event_id into eid;
 if eid is null then raise exception 'Only the recipient can acknowledge this update' using errcode='42501'; end if;
 return true;
end $$;

-- Server-side lifecycle events, based on committed workspace changes.
-- Existing completion and checklist history retain their original timestamps in the UI;
-- source keys allow new events to be merged without duplicating these records.
create function orbit_activity_internal.capture_workspace()
returns trigger language plpgsql security definer set search_path='' as $$
declare a jsonb; old_a jsonb; s text; ev jsonb; old_stage text; new_stage text; person text; key text;
begin
 if new.payload->'activities' is not distinct from old.payload->'activities' then return new; end if;
 select 'm'||member_slot into s from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active;
 for a,old_a in
  select n.v,o.v from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) n(v)
  left join jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) o(v)
  on o.v->>'id'=n.v->>'id' where n.v is distinct from o.v and coalesce(n.v->>'id','')<>''
 loop
  if old_a is null then
   perform orbit_activity_internal.emit(a,'Activity created',s,case when coalesce(a->>'ownerId','')<>'' then 'Assigned to '||coalesce((select display_name from public.orbit_allowed_emails where 'm'||member_slot=a->>'ownerId'),a->>'ownerId') else '' end,false,'created');
   continue;
  end if;
  if (a->>'ownerId',a->>'coLeadId') is distinct from (old_a->>'ownerId',old_a->>'coLeadId') then
   select coalesce(string_agg(coalesce(nullif(display_name,''),'Member '||member_slot),', ' order by member_slot),'Not assigned') into person from public.orbit_allowed_emails where 'm'||member_slot in (a->>'ownerId',a->>'coLeadId');
   perform orbit_activity_internal.emit(a,'Assignment changed',s,person,false);
  end if;
  if a->>'date' is distinct from old_a->>'date' then
   perform orbit_activity_internal.emit(a,'Deadline changed',s,coalesce(old_a->>'date','—')||' → '||coalesce(a->>'date','—'),true);
  end if;
  old_stage:=coalesce(nullif(old_a->>'stage',''),old_a->>'status','');
  new_stage:=coalesce(nullif(a->>'stage',''),a->>'status','');
  if old_stage is distinct from new_stage then
   if new_stage='In progress' and old_stage not in ('Done','Review') then perform orbit_activity_internal.emit(a,'Work started',s,'',false);
   elsif old_stage in ('Done','Review') and new_stage in ('To do','Planned','In progress','Backlog') then perform orbit_activity_internal.emit(a,'Returned for further work',s,old_stage||' → '||new_stage,true);
   elsif new_stage='Done' and a->'completion' is distinct from old_a->'completion' and a->'completion'->>'id' is not null then null; -- completion signal already exists
   else perform orbit_activity_internal.emit(a,'Status changed',s,old_stage||' → '||new_stage,new_stage='Done');
   end if;
  end if;
  if a->'completion' is distinct from old_a->'completion' and a->'completion'->>'id' is not null and a->'completion'->>'id' is distinct from old_a->'completion'->>'id' then
   ev:=a->'completion';
   perform orbit_activity_internal.emit(a,'Completion submitted',s,coalesce(ev->>'note',''),false,'completion:'||(ev->>'id'));
  end if;
  if a->'checklistHistory' is distinct from old_a->'checklistHistory' and jsonb_typeof(a->'checklistHistory')='array' then
   for ev in select v from jsonb_array_elements(a->'checklistHistory') v where not (case when jsonb_typeof(old_a->'checklistHistory')='array' then old_a->'checklistHistory' else '[]'::jsonb end @> jsonb_build_array(v))
   loop
    key:='checklist:'||coalesce(ev->>'item','')||':'||coalesce(ev->>'at','')||':'||coalesce(ev->>'done','');
    perform orbit_activity_internal.emit(a,'Checklist updated',s,(case when ev->>'done'='true' then 'Completed: ' else 'Reopened: ' end)||coalesce(ev->>'text',''),false,key);
   end loop;
  end if;
 end loop;
 return new;
end $$;
create trigger orbit_activity_timeline_capture after update of payload on public.orbit_workspace for each row execute function orbit_activity_internal.capture_workspace();

revoke all on all functions in schema orbit_activity_internal from public,anon,authenticated;
grant execute on function orbit_activity_internal.send_update(text,text,text,uuid),orbit_activity_internal.feed(text,integer),orbit_activity_internal.ack(uuid) to authenticated;

-- API-facing wrappers run as invoker; only narrowly scoped private functions elevate.
create function public.orbit_activity_update(p_activity text,p_kind text,p_body text,p_request uuid)
returns uuid language sql security invoker set search_path='' as $$ select orbit_activity_internal.send_update(p_activity,p_kind,p_body,p_request) $$;
create function public.orbit_activity_feed(p_activity text default null,p_offset integer default 0)
returns jsonb language sql stable security invoker set search_path='' as $$ select orbit_activity_internal.feed(p_activity,p_offset) $$;
create function public.orbit_activity_ack(p_event uuid)
returns boolean language sql security invoker set search_path='' as $$ select orbit_activity_internal.ack(p_event) $$;
revoke all on function public.orbit_activity_update(text,text,text,uuid),public.orbit_activity_feed(text,integer),public.orbit_activity_ack(uuid) from public,anon,authenticated;
grant execute on function public.orbit_activity_update(text,text,text,uuid),public.orbit_activity_feed(text,integer),public.orbit_activity_ack(uuid) to authenticated;
