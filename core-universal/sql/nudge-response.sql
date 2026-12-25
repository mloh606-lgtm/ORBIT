CREATE OR REPLACE FUNCTION orbit_core.activity_nudge_response(p_activity jsonb, p_actor uuid, p_event text, p_choice text, p_now timestamp with time zone, p_timezone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE e jsonb; idx bigint; result jsonb:=p_activity; day date; 
BEGIN
 IF p_choice IS NULL OR p_choice NOT IN ('accept','later','dismiss') OR p_now IS NULL OR p_actor IS NULL THEN RAISE EXCEPTION 'Invalid response' USING ERRCODE='22023'; END IF;
 SELECT x,ord INTO STRICT e,idx FROM jsonb_array_elements(coalesce(p_activity->'nudges','[]')) WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_event;
 IF e->>'to' IS DISTINCT FROM p_actor::text OR coalesce(e->>'seen','false')='true' OR orbit_core.nudge_effective_release(e) IS NULL OR orbit_core.nudge_effective_release(e)>p_now OR coalesce((e->>'snoozeUntil')::timestamptz>p_now,false) THEN RAISE EXCEPTION 'Nudge response denied' USING ERRCODE='42501'; END IF;
 IF p_choice='later' THEN e:=e||jsonb_build_object('snoozeUntil',p_now+interval '2 hours');
 ELSE
 e:=e||jsonb_build_object('seen',true,'seenAt',p_now,'response',p_choice); e:=e||jsonb_build_object('ackAt',p_now);
 IF p_choice='accept' THEN
 IF NOT orbit_core.nudge_recipient_eligible(p_activity,p_actor) OR coalesce(p_activity->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_activity->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity no longer eligible' USING ERRCODE='42501'; END IF;
 day:=least((p_now AT TIME ZONE p_timezone)::date,(p_activity->>'date')::date,(p_activity->'planDate'->>p_actor::text)::date);
 result:=result||jsonb_build_object('planDate',coalesce(result->'planDate','{}')||jsonb_build_object(p_actor::text,day));
 e:=e||jsonb_build_object('progressAtAcceptance',coalesce((p_activity->>'progress')::numeric,0));
 END IF; END IF;
 RETURN jsonb_set(result,ARRAY['nudges',(idx-1)::text],e,false);
END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.nudge_release_at(p_day date, p_deadline date, p_now timestamp with time zone, p_timezone text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$ BEGIN IF p_now IS NULL THEN RAISE EXCEPTION 'Missing clock' USING ERRCODE='22023'; END IF; IF p_day IS NULL THEN RETURN p_now; END IF; IF p_deadline IS NULL OR p_day<(p_now AT TIME ZONE p_timezone)::date OR p_day>p_deadline THEN RAISE EXCEPTION 'Invalid Early Nudge day' USING ERRCODE='22023'; END IF; RETURN (p_day+time '09:00') AT TIME ZONE p_timezone; END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.simple_nudge_acknowledgement(p_activity jsonb, p_actor uuid, p_event text, p_now timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$ DECLARE e jsonb; pos bigint; BEGIN SELECT x,ord INTO STRICT e,pos FROM jsonb_array_elements(coalesce(p_activity->'nudges','[]')) WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_event; IF p_actor IS NULL OR e->>'to' IS DISTINCT FROM p_actor::text OR e->>'seen'='true' OR p_now IS NULL OR orbit_core.nudge_effective_release(e) IS NULL OR orbit_core.nudge_effective_release(e)>p_now OR coalesce((e->>'snoozeUntil')::timestamptz,'-infinity'::timestamptz)>p_now THEN RAISE EXCEPTION 'ORBIT_NUDGE_ACK_DENIED' USING ERRCODE='42501'; END IF; e:=e||jsonb_build_object('seen',true,'seenAt',p_now); e:=e||jsonb_build_object('ackAt',p_now); RETURN jsonb_set(p_activity,ARRAY['nudges',(pos-1)::text],e,false); END $function$
;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;
