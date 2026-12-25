CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.validate_completion_ack(p_old jsonb, p_new jsonb, p_actor uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE ov jsonb:=p_old->'completion'; nv jsonb:=p_new->'completion';
BEGIN
IF ov IS NOT DISTINCT FROM nv THEN RETURN; END IF;
IF NOT (coalesce(p_old->>'stage'='Done',false) OR coalesce(p_old->>'status'='Done',false)) AND (coalesce(p_new->>'stage'='Done',false) OR coalesce(p_new->>'status'='Done',false)) THEN RETURN; END IF;
IF ov IS NULL OR nv IS NULL OR p_actor IS NULL OR p_actor::text NOT IN (coalesce(ov->>'to',''),coalesce(p_old->>'createdBy','')) OR nv-ARRAY['seen','ackBy'] IS DISTINCT FROM ov-ARRAY['seen','ackBy'] OR (nv->'seen' IS DISTINCT FROM ov->'seen' AND (ov->>'to' IS DISTINCT FROM p_actor::text OR nv->'seen' IS DISTINCT FROM 'true'::jsonb)) OR jsonb_typeof(coalesce(nv->'ackBy','[]'::jsonb)) IS DISTINCT FROM 'array' OR NOT coalesce(nv->'ackBy','[]'::jsonb) @> coalesce(ov->'ackBy','[]'::jsonb) OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(nv->'ackBy','[]'::jsonb)) x WHERE x IS DISTINCT FROM p_actor::text AND NOT coalesce(ov->'ackBy','[]'::jsonb)?x) THEN RAISE EXCEPTION 'Completion acknowledgement denied' USING ERRCODE='42501'; END IF;
END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.validate_completion_actor(p_old jsonb, p_new jsonb, p_actor uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE was_done boolean; now_done boolean;
BEGIN
was_done:=coalesce(p_old->>'stage'='Done',false) OR coalesce(p_old->>'status'='Done',false);
now_done:=coalesce(p_new->>'stage'='Done',false) OR coalesce(p_new->>'status'='Done',false);
IF NOT was_done AND now_done THEN
IF p_actor IS NULL OR p_actor::text IS DISTINCT FROM coalesce(nullif(p_old->>'ownerId',''),p_old->>'createdBy') OR p_new->'completion'->>'by' IS DISTINCT FROM p_actor::text THEN RAISE EXCEPTION 'Only the accountable owner may complete' USING ERRCODE='42501'; END IF;
ELSIF was_done AND NOT now_done THEN
IF p_actor IS NULL OR p_actor::text IS DISTINCT FROM p_old->>'createdBy' OR p_new->'completion' IS DISTINCT FROM p_old->'completion' OR coalesce(p_new->'reopenHistory','[]'::jsonb)=coalesce(p_old->'reopenHistory','[]'::jsonb) THEN RAISE EXCEPTION 'Recorded creator reopening required' USING ERRCODE='42501'; END IF;
END IF;
END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.validate_completion_history_prefix(p_old jsonb, p_new jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE k text; ov jsonb; nv jsonb;
BEGIN
FOREACH k IN ARRAY ARRAY['completionHistory','reopenHistory'] LOOP
ov:=coalesce(p_old->k,'[]'::jsonb); nv:=coalesce(p_new->k,'[]'::jsonb);
IF ov IS NOT DISTINCT FROM nv THEN CONTINUE; END IF;
IF jsonb_typeof(ov) IS DISTINCT FROM 'array' OR jsonb_typeof(nv) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid completion history' USING ERRCODE='22023'; END IF;
IF jsonb_array_length(nv)<jsonb_array_length(ov) OR EXISTS(SELECT 1 FROM jsonb_array_elements(ov) WITH ORDINALITY z(x,n) WHERE x IS DISTINCT FROM nv->((n-1)::int)) THEN RAISE EXCEPTION 'Recorded completion history is append-only' USING ERRCODE='42501'; END IF;
END LOOP;
END $function$
;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;
