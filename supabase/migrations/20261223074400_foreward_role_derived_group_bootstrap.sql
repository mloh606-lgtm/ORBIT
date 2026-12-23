-- Role-derived FOREWARD access; sister-company executives receive no NexPipo payload.
CREATE OR REPLACE FUNCTION public.foreward_bootstrap_v1()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  result jsonb; group_data jsonb; legacy_role text;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RETURN jsonb_build_object('authorized',false);END IF;
  -- Existing subsidiary membership and executive designation are the sole gate.
  group_data:=public.foreward_group_overview_v1();
  IF jsonb_array_length(coalesce(group_data->'subsidiaries','[]'))=0 THEN RETURN jsonb_build_object('authorized',false);END IF;
  SELECT x->>'executive_role' INTO legacy_role FROM jsonb_array_elements(group_data->'subsidiaries') x WHERE x->>'status'='legacy';
  IF legacy_role IS NULL THEN
    RETURN jsonb_build_object('authorized',true,'legacy_authorized',false,'group',group_data);
  END IF;
  SELECT jsonb_build_object(
    'authorized', true,
    'legacy_authorized',true,
    'executive_role',legacy_role,
    'group',group_data,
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
$function$;

REVOKE ALL ON FUNCTION public.foreward_bootstrap_v1() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.foreward_bootstrap_v1() TO authenticated;
