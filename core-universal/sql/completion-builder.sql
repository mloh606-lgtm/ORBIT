CREATE OR REPLACE FUNCTION orbit_core.complete_activity(p_old jsonb,p_actor uuid,p_note text,p_now timestamptz,p_event uuid) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $f$
DECLARE e jsonb; a jsonb;
BEGIN
IF p_actor IS NULL OR p_actor::text IS DISTINCT FROM coalesce(nullif(p_old->>'ownerId',''),p_old->>'createdBy') OR coalesce(p_old->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_old->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Completion denied' USING ERRCODE='42501'; END IF;
IF length(coalesce(p_note,''))>500 OR p_now IS NULL OR p_event IS NULL THEN RAISE EXCEPTION 'Invalid completion' USING ERRCODE='22023'; END IF;
e:=jsonb_build_object('id',p_event,'by',p_actor,'to',coalesce(nullif(p_old->>'assignedBy',''),p_old->>'createdBy')::uuid,'at',p_now,'note',coalesce(p_note,''),'seen',false,'checklist',CASE WHEN jsonb_typeof(p_old->'checklist')='array' THEN p_old->'checklist' ELSE '[]'::jsonb END);
a:=p_old||jsonb_build_object('stage','Done','status','Done','progress',100,'completion',e,'completionHistory',coalesce(p_old->'completionHistory','[]')||jsonb_build_array(e));
PERFORM orbit_core.validate_completion_actor(p_old,a,p_actor);
PERFORM orbit_core.validate_completion_ack(p_old,a,p_actor);
PERFORM orbit_core.validate_completion_history_prefix(p_old,a);
RETURN a;
END $f$;
REVOKE ALL ON FUNCTION orbit_core.complete_activity(jsonb,uuid,text,timestamptz,uuid) FROM PUBLIC,anon,authenticated;
