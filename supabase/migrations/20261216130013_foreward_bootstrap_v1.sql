-- One read-only RLS-protected snapshot for FOREWARD; no new data privileges.
CREATE OR REPLACE FUNCTION public.foreward_bootstrap_v1()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  result jsonb;
BEGIN
  IF (SELECT auth.uid()) IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.orbit_allowed_emails
    WHERE email = lower((SELECT auth.jwt()) ->> 'email')
      AND is_active = true AND role = 'admin'
  ) THEN
    RETURN jsonb_build_object('authorized', false);
  END IF;
  SELECT jsonb_build_object(
    'authorized', true,
    'workspace', (SELECT payload FROM public.orbit_workspace WHERE id = 'main'),
    'tray', COALESCE((
      SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at DESC, t.id DESC)
      FROM (SELECT id,title,description,status,category,start_date,due_date,created_at,assigned_slot FROM public.orbit_intray) t
    ), '[]'::jsonb),
    'commitments', COALESCE((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.request_id) FROM public.orbit_direction_commitments c), '[]'::jsonb),
    'outcomes', COALESCE((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.request_id) FROM public.orbit_direction_outcomes o), '[]'::jsonb),
    'organisation', (SELECT to_jsonb(p) FROM (
      SELECT organisation_name,workspace_name,business_type,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config
      FROM public.orbit_organisation WHERE id = true
    ) p)
  ) INTO result;
  RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.foreward_bootstrap_v1() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.foreward_bootstrap_v1() TO authenticated;
