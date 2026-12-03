-- Apply after orbit_google_events.sql in a fresh database.
-- Already applied on the ORBIT Supabase production project on 2026-12-03.
alter table public.orbit_google_events add column if not exists active boolean not null default true;
alter table public.orbit_google_events add column if not exists customer_id text;
create index if not exists orbit_google_events_active_date on public.orbit_google_events(active,start_at);
create index if not exists orbit_google_events_customer_id_idx on public.orbit_google_events(customer_id);
grant update(customer_id) on public.orbit_google_events to authenticated;
create or replace function public.orbit_apply_google_events(
 p_calendar_id text,p_from timestamptz,p_to timestamptz,p_events jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare e record; sync_run uuid := gen_random_uuid(); imported integer := 0; removed integer := 0;
begin
 if p_calendar_id <> 'song.recruit@gmail.com' or p_calendar_id is null then raise exception 'Unexpected calendar'; end if;
 if p_from is null or p_to is null or p_to <= p_from or p_to-p_from > interval '400 days' then raise exception 'Invalid sync range'; end if;
 if jsonb_typeof(p_events) <> 'array' or jsonb_array_length(p_events) > 50000 then raise exception 'Invalid event payload'; end if;
 for e in select * from jsonb_to_recordset(p_events) as x(
   id text,google_event_id text,title text,start_at timestamptz,end_at timestamptz,
   all_day boolean,location text,description text,google_url text)
 loop
  if e.google_event_id is null or length(e.google_event_id)=0 or e.id <> p_calendar_id||'|'||e.google_event_id
  or e.start_at is null or e.end_at is null or e.end_at<=e.start_at then raise exception 'Invalid event entry'; end if;
  insert into public.orbit_google_events
   (id,calendar_id,google_event_id,title,start_at,end_at,all_day,location,description,google_url,last_seen_run,updated_at,active)
  values
   (e.id,p_calendar_id,e.google_event_id,left(coalesce(e.title,'Busy'),300),e.start_at,e.end_at,
   coalesce(e.all_day,false),left(coalesce(e.location,''),500),'',left(coalesce(e.google_url,''),1000),sync_run,now(),true)
  on conflict(id) do update set
   title=excluded.title,start_at=excluded.start_at,end_at=excluded.end_at,
   all_day=excluded.all_day,location=excluded.location,description=excluded.description,
   google_url=excluded.google_url,last_seen_run=excluded.last_seen_run,updated_at=now(),active=true;
  imported := imported+1;
 end loop;
 update public.orbit_google_events set active=false,updated_at=now()
 where calendar_id=p_calendar_id and active=true and start_at>=p_from and start_at<p_to
 and last_seen_run is distinct from sync_run;
 get diagnostics removed=row_count;
 return jsonb_build_object('imported',imported,'removed',removed);
end $$;
revoke all on function public.orbit_apply_google_events(text,timestamptz,timestamptz,jsonb) from public,anon,authenticated;
grant execute on function public.orbit_apply_google_events(text,timestamptz,timestamptz,jsonb) to service_role;
