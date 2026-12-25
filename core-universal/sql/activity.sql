CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.participant(a jsonb, s uuid)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 select coalesce(s::text in (a->>'createdBy',a->>'ownerId',a->>'coLeadId'),false)
$function$
;

CREATE OR REPLACE FUNCTION orbit_core.protected_fields(a jsonb)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 SELECT CASE WHEN a IS NULL THEN NULL ELSE
 (a - ARRAY['planOrder','planDate','planHistory','nudges','completion','completionHistory'])
 || CASE WHEN jsonb_typeof(a->'completion')='object' THEN jsonb_build_object('completion',(a->'completion')-ARRAY['ackBy','seen']) ELSE '{}'::jsonb END
 || CASE WHEN jsonb_typeof(a->'completionHistory')='array' THEN jsonb_build_object('completionHistory',coalesce((SELECT jsonb_agg(e-ARRAY['ackBy','seen'] ORDER BY ord) FROM jsonb_array_elements(a->'completionHistory') WITH ORDINALITY x(e,ord)),'[]'::jsonb)) ELSE '{}'::jsonb END
 END
$function$
;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;
