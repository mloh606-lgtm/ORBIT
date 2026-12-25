CREATE OR REPLACE FUNCTION orbit_core.validate_ranked_choreography_move(p_activities jsonb, p_persona text, p_actor uuid, p_person uuid, p_day date, p_activity text, p_after text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
DECLARE before_ids text[]; natural_ids text[]; a jsonb; 
BEGIN
 IF p_day IS NULL OR p_activity IS NULL THEN RAISE EXCEPTION 'Invalid movement' USING ERRCODE='22023'; END IF;
 before_ids:=orbit_core.choreography_ranked_queue(p_activities,p_person::text,p_day,false);
 IF NOT orbit_core.valid_choreography_move(before_ids,p_after,p_activity) THEN RAISE EXCEPTION 'Invalid single activity movement' USING ERRCODE='22023'; END IF;
 SELECT x INTO STRICT a FROM jsonb_array_elements(p_activities) x WHERE x->>'id'=p_activity;
 IF NOT orbit_core.can_choreograph_activity(p_persona,p_actor,p_person,a) THEN RAISE EXCEPTION 'Choreography authority denied' USING ERRCODE='42501'; END IF;
 natural_ids:=orbit_core.choreography_ranked_queue(p_activities,p_person::text,p_day,true);
 RETURN jsonb_build_object('fromRank',array_position(before_ids,p_activity)-1,'rank',array_position(p_after,p_activity)-1,'naturalRank',array_position(natural_ids,p_activity)-1,'changed',array_position(p_after,p_activity)<>array_position(natural_ids,p_activity));
END $function$
;
REVOKE ALL ON FUNCTION orbit_core.validate_ranked_choreography_move(jsonb,text,uuid,uuid,date,text,text[]) FROM PUBLIC,anon,authenticated;
