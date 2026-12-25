CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.should_capture_history(p_old jsonb, p_new jsonb, p_enabled boolean)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ SELECT p_enabled AND p_old IS DISTINCT FROM p_new $function$
;

CREATE OR REPLACE FUNCTION orbit_core.validate_recovery_activity_history(p_current jsonb, p_target jsonb)
 RETURNS void
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$ DECLARE a jsonb;b jsonb; mutable text[]:=ARRAY['title','type','customerId','startDate','date','time','priority','storyPoints','location','notes']; BEGIN
FOR a,b IN SELECT x.v,y.v FROM jsonb_array_elements(p_current->'activities') x(v) FULL JOIN jsonb_array_elements(p_target->'activities') y(v) ON x.v->>'id'=y.v->>'id' WHERE x.v IS DISTINCT FROM y.v LOOP
IF a IS NULL OR b IS NULL THEN RAISE EXCEPTION 'Restore would add or remove an activity; use the authorised activity lifecycle instead'; END IF;
IF a-mutable IS DISTINCT FROM b-mutable THEN RAISE EXCEPTION 'Restore would alter protected activity lifecycle, links or history'; END IF;
END LOOP; END $function$
;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;
