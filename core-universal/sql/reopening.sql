CREATE OR REPLACE FUNCTION orbit_core.reopen_completed_activity(p_old jsonb,p_actor uuid,p_now timestamptz,p_event uuid,p_historical_ref text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $f$
DECLARE e jsonb; a jsonb;
BEGIN
IF p_actor IS NULL OR p_actor::text IS DISTINCT FROM p_old->>'createdBy' OR NOT (coalesce(p_old->>'status'='Done',false) OR coalesce(p_old->>'stage'='Done',false)) THEN RAISE EXCEPTION 'Reopen denied' USING ERRCODE='42501'; END IF;
IF p_now IS NULL OR p_event IS NULL THEN RAISE EXCEPTION 'Invalid event' USING ERRCODE='22023'; END IF;
e:=jsonb_build_object('id',p_event,'by',p_actor,'at',p_now,'stage','To do');
IF coalesce(p_old->'completion'->>'id','')<>'' THEN e:=e||jsonb_build_object('completionId',p_old->'completion'->>'id'); ELSIF nullif(p_historical_ref,'') IS NOT NULL THEN e:=e||jsonb_build_object('historicalCompletionRef',p_historical_ref,'completionEvidence','historical_status'); ELSE RAISE EXCEPTION 'Completion evidence required' USING ERRCODE='42501'; END IF;
a:=p_old||jsonb_build_object('stage','To do','status','Planned','progress',0,'reopenHistory',coalesce(p_old->'reopenHistory','[]')||jsonb_build_array(e));
PERFORM orbit_core.validate_completion_actor(p_old,a,p_actor); PERFORM orbit_core.validate_completion_history_prefix(p_old,a); RETURN a;
END $f$;
REVOKE ALL ON FUNCTION orbit_core.reopen_completed_activity(jsonb,uuid,timestamptz,uuid,text) FROM PUBLIC,anon,authenticated;
