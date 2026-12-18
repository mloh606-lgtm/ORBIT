# Live audit migrations — 18 December 2026

Exact statements recorded in Supabase migration history. Already applied to production. For baseline reconciliation only; do not rerun on production. Requires preceding schema migrations. Test on isolated staging before provisioning.

## 20261218140713 — orbit_revoke_unnecessary_table_privileges

```sql
REVOKE TRUNCATE, TRIGGER ON TABLE public.orbit_workspace, public.orbit_allowed_emails, public.orbit_google_events FROM anon, authenticated;
```

## 20261218140751 — orbit_protect_executive_accounts

```sql
SET LOCAL lock_timeout='5s';
CREATE OR REPLACE FUNCTION public.orbit_manage_member(p_email text, p_member_slot smallint, p_role text, p_display_name text, p_is_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE normalized_email text; caller_email text; target public.orbit_allowed_emails%rowtype; caller_is_ceo boolean;
BEGIN
 lock table public.orbit_allowed_emails in share row exclusive mode;
 caller_email:=lower(auth.jwt()->>'email');
 IF auth.uid() IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=caller_email AND a.is_active AND a.role='admin'
 ) THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING errcode='42501'; END IF;
 normalized_email:=lower(btrim(coalesce(p_email,'')));
 IF length(normalized_email)>254 OR normalized_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
   RAISE EXCEPTION 'Enter a valid email address';
 END IF;
 IF p_member_slot IS NULL OR p_member_slot NOT BETWEEN 1 AND 5 THEN
   RAISE EXCEPTION 'Member slot must be 1 to 5';
 END IF;
 IF p_role IS NULL OR p_role NOT IN ('admin','member','observer','lead','pm') THEN
   RAISE EXCEPTION 'Select a valid persona';
 END IF;
 IF p_is_active IS NULL THEN RAISE EXCEPTION 'Member status is required'; END IF;
 IF length(btrim(coalesce(p_display_name,''))) NOT BETWEEN 1 AND 80 THEN
   RAISE EXCEPTION 'Name must have 1 to 80 characters';
 END IF;
 IF normalized_email=caller_email AND (p_role<>'admin' OR NOT p_is_active) THEN
   RAISE EXCEPTION 'You cannot revoke your own administrator access';
 END IF;
 SELECT * INTO target FROM public.orbit_allowed_emails a WHERE a.email=normalized_email;
 SELECT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=caller_email AND a.is_active AND a.role='admin' AND a.executive_role='ceo') INTO caller_is_ceo;
 IF target.executive_role IN ('ceo','coo') AND NOT caller_is_ceo
    AND (target.email IS DISTINCT FROM caller_email OR target.member_slot IS DISTINCT FROM p_member_slot OR target.role IS DISTINCT FROM p_role OR target.is_active IS DISTINCT FROM p_is_active) THEN
   RAISE EXCEPTION 'Only the CEO may change executive accounts' USING errcode='42501';
 END IF;
 IF EXISTS(
   SELECT 1 FROM public.orbit_allowed_emails a
   WHERE a.member_slot=p_member_slot AND a.email<>normalized_email
 ) THEN RAISE EXCEPTION 'That colour slot is already occupied'; END IF;
 INSERT INTO public.orbit_allowed_emails AS a(email,member_slot,role,display_name,is_active)
 VALUES(normalized_email,p_member_slot,p_role,btrim(p_display_name),p_is_active)
 ON CONFLICT(email) DO UPDATE
 SET member_slot=excluded.member_slot,role=excluded.role,
     display_name=excluded.display_name,is_active=excluded.is_active;
 IF NOT EXISTS (SELECT 1 FROM public.orbit_allowed_emails WHERE role='admin' AND is_active) THEN
   RAISE EXCEPTION 'At least one active administrator is required';
 END IF;
END $function$;
CREATE OR REPLACE FUNCTION public.orbit_remove_member(p_email text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE normalized_email text;
BEGIN
 lock table public.orbit_allowed_emails in share row exclusive mode;
 IF auth.uid() IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin'
 ) THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING errcode='42501'; END IF;
 normalized_email:=lower(btrim(coalesce(p_email,'')));
 IF normalized_email=lower(auth.jwt()->>'email') THEN
   RAISE EXCEPTION 'You cannot remove yourself';
 END IF;
 IF EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=normalized_email AND a.executive_role IN ('ceo','coo'))
 AND NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin' AND a.executive_role='ceo') THEN
   RAISE EXCEPTION 'Only the CEO may remove executive accounts' USING errcode='42501';
 END IF;
 DELETE FROM public.orbit_allowed_emails WHERE email=normalized_email;
 IF NOT EXISTS (SELECT 1 FROM public.orbit_allowed_emails WHERE role='admin' AND is_active) THEN
   RAISE EXCEPTION 'At least one active administrator is required';
 END IF;
END $function$;

```

## 20261218140801 — orbit_calendar_coordinator_assignment

```sql
-- R6.8 candidate: NOT APPLIED. Existing restrictive policy alone does not allow UPDATE.
-- Existing column grants only permit customer_id, internal_notes, owner_slot, project_id.
-- This narrowly permits the same active coordinator roles; Google-owned fields remain ungranted.
CREATE POLICY orbit_calendar_coordinator_assignment
 ON public.orbit_google_events AS PERMISSIVE FOR UPDATE TO authenticated
 USING ((SELECT auth.uid()) IS NOT NULL AND EXISTS (SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower((SELECT auth.jwt())->>'email') AND a.is_active AND a.role IN ('admin','lead','pm')))
 WITH CHECK ((SELECT auth.uid()) IS NOT NULL AND EXISTS (SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=lower((SELECT auth.jwt())->>'email') AND a.is_active AND a.role IN ('admin','lead','pm')));

```

## 20261218140954 — orbit_optimise_live_auth_policy_expressions

```sql
SET LOCAL lock_timeout='5s'; SET LOCAL search_path=public,pg_catalog;
DO $orbit$
DECLARE r record; u text; w text; stmt text; n int:=0;
BEGIN
 FOR r IN SELECT * FROM pg_policies WHERE schemaname='public' AND tablename LIKE 'orbit\_%' ESCAPE '\' LOOP
 u:=regexp_replace(r.qual,'(\(SELECT auth\.(uid|jwt)\(\)( AS (uid|jwt))?\))|auth\.(uid|jwt)\(\)', 'ORBIT_AUTH_PLACEHOLDER', 'gi');
 -- use negative lookbehind to exclude already wrapped calls in canonical pg_policies output
 u:=regexp_replace(r.qual,'(?<!SELECT )auth\.(uid|jwt)\(\)','(SELECT auth.\1())','gi');
 w:=regexp_replace(r.with_check,'(?<!SELECT )auth\.(uid|jwt)\(\)','(SELECT auth.\1())','gi');
 IF u IS DISTINCT FROM r.qual OR w IS DISTINCT FROM r.with_check THEN
 stmt:=format('ALTER POLICY %I ON %I.%I',r.policyname,r.schemaname,r.tablename);
 IF u IS DISTINCT FROM r.qual THEN stmt:=stmt||' USING ('||u||')'; END IF;
 IF w IS DISTINCT FROM r.with_check THEN stmt:=stmt||' WITH CHECK ('||w||')'; END IF;
 EXECUTE stmt; n:=n+1;
 END IF;
 END LOOP;
 IF n>58 THEN RAISE EXCEPTION 'Unexpected policy count %',n; END IF;
END $orbit$;
```

## 20261218141037 — orbit_foreign_key_indexes_and_project_read_policy

```sql
SET LOCAL lock_timeout='5s'; CREATE INDEX IF NOT EXISTS orbit_meeting_decisions_followup_id_idx ON public.orbit_meeting_decisions(followup_id); CREATE INDEX IF NOT EXISTS orbit_workspace_updated_by_idx ON public.orbit_workspace(updated_by); DROP POLICY orbit_member_read ON public.orbit_projects;
```

## 20261218141329 — orbit_preserve_foreward_nudges_on_retained_activities

```sql
SET LOCAL lock_timeout='5s';
CREATE OR REPLACE FUNCTION orbit_private.guard_foreward_nudge()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 if exists (
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance']
 from jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) b where b->>'id'=a->>'id')
 except all
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance']
 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'CEO or COO authorisation required to remove Foreward nudges' using errcode='42501'; end if;
 return new;
end $function$

```

## 20261218141745 — orbit_restrict_foreward_nudge_responses_to_recipient

```sql
SET LOCAL lock_timeout='5s';
CREATE OR REPLACE FUNCTION orbit_private.guard_foreward_nudge()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 if exists (
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance']
 from jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) b where b->>'id'=a->>'id')
 except all
 select a->>'id', n-array['seen','seenAt','response','snoozeUntil','progressAtAcceptance']
 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'CEO or COO authorisation required to remove Foreward nudges' using errcode='42501'; end if;
 if exists (
 select a->>'id', n
 from jsonb_array_elements(case when jsonb_typeof(new.payload->'activities')='array' then new.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 and not exists(select 1 from public.orbit_allowed_emails m where m.email=lower(auth.jwt()->>'email') and m.is_active and 'm'||m.member_slot=n->>'to')
 except all
 select a->>'id', n
 from jsonb_array_elements(case when jsonb_typeof(old.payload->'activities')='array' then old.payload->'activities' else '[]'::jsonb end) a
 cross join lateral jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) n
 where upper(n->>'source')='FOREWARD'
 ) then raise exception 'Only the designated recipient may respond to Foreward nudges' using errcode='42501'; end if;
 return new;
end $function$

```
