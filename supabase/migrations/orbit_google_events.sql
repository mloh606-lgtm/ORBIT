-- Additive Google calendar import. Existing ORBIT workspace and activity records remain unchanged.
create table if not exists public.orbit_google_events (
 id text primary key,
 calendar_id text not null,
 google_event_id text not null,
 title text not null default 'Busy',
 start_at timestamptz not null,
 end_at timestamptz not null,
 all_day boolean not null default false,
 location text not null default '',
 description text not null default '',
 google_url text not null default '',
 project_id uuid references public.orbit_projects(id) on delete set null,
 owner_slot smallint check (owner_slot between 1 and 5),
 internal_notes text not null default '',
 active boolean not null default true,
 customer_id text,
 last_seen_run uuid,
 imported_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(calendar_id,google_event_id),
 check (end_at > start_at)
);
create index if not exists orbit_google_events_range on public.orbit_google_events(start_at);
create index if not exists orbit_google_events_project on public.orbit_google_events(project_id);
alter table public.orbit_google_events enable row level security;
grant select on public.orbit_google_events to authenticated;
grant update(project_id,customer_id,owner_slot,internal_notes) on public.orbit_google_events to authenticated;
create policy orbit_google_events_team_read on public.orbit_google_events
for select to authenticated using (
 (select auth.uid()) is not null
 and exists (select 1 from public.orbit_allowed_emails a
 where a.email=lower(auth.jwt()->>'email') and a.is_active)
);
create policy orbit_google_events_team_assign on public.orbit_google_events
for update to authenticated using (
 (select auth.uid()) is not null
 and exists (select 1 from public.orbit_allowed_emails a
 where a.email=lower(auth.jwt()->>'email') and a.is_active)
) with check (
 (select auth.uid()) is not null
 and exists (select 1 from public.orbit_allowed_emails a
 where a.email=lower(auth.jwt()->>'email') and a.is_active)
);
-- All active members may read project names for calendar association, while project writes keep existing restrictions.
create policy orbit_google_project_names_read on public.orbit_projects
for select to authenticated using (
 (select auth.uid()) is not null
 and exists (select 1 from public.orbit_allowed_emails a
 where a.email=lower(auth.jwt()->>'email') and a.is_active)
);
