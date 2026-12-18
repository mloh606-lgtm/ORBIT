-- R6.8 candidate: NOT APPLIED; review and apply via approved migration.
-- Revoke whole-table privileges on three affected tables; do not change SELECT/INSERT/UPDATE/DELETE or existing function grants.
SET LOCAL lock_timeout='5s';
REVOKE TRUNCATE, TRIGGER ON TABLE public.orbit_allowed_emails, public.orbit_google_events, public.orbit_workspace FROM anon, authenticated, PUBLIC;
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
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r' AND c.relname LIKE 'orbit\_%' ESCAPE '\' AND (has_table_privilege('anon',c.oid,'TRUNCATE') OR has_table_privilege('authenticated',c.oid,'TRUNCATE') OR has_table_privilege('anon',c.oid,'TRIGGER') OR has_table_privilege('authenticated',c.oid,'TRIGGER'))) THEN RAISE EXCEPTION 'Unexpected unsafe client table privilege remains'; END IF;
END $$;
