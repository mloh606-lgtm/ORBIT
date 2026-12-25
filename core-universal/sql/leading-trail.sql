CREATE OR REPLACE FUNCTION orbit_core.validate_leading_trail(p_activity jsonb, p_persona text, p_actor uuid, p_person uuid, p_action text, p_new_date date, p_view_day date, p_today date, p_reason text)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
DECLARE deadline date; old_day date;
BEGIN
 IF NOT orbit_core.can_choreograph_activity(p_persona,p_actor,p_person,p_activity) THEN RAISE EXCEPTION 'Trail authority denied' USING ERRCODE='42501'; END IF;
 deadline:=nullif(p_activity->>'date','')::date;
 IF deadline IS NULL OR p_action IS NULL OR p_action NOT IN ('planned','returned','deferred','declined','restored') THEN RAISE EXCEPTION 'Invalid trail action' USING ERRCODE='22023'; END IF;
 IF p_action='planned' THEN RETURN coalesce(p_new_date<=deadline,false); END IF;
 old_day:=nullif(p_activity->'planDate'->>p_person::text,'')::date;
 IF p_action='restored' THEN RETURN old_day IS NOT NULL; END IF;
 IF old_day IS NULL OR p_view_day IS NULL OR p_today IS NULL OR deadline<=p_view_day OR deadline<=p_today THEN RETURN false; END IF;
 IF p_action='declined' THEN RETURN coalesce(p_actor=p_person AND length(btrim(p_reason))>=3,false); END IF;
 IF p_action='deferred' THEN RETURN coalesce(p_new_date>p_view_day AND p_new_date>old_day AND p_new_date<=deadline AND p_new_date>=p_today,false); END IF;
 RETURN true;
END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.leading_trail_transition(p_activity jsonb, p_persona text, p_actor uuid, p_person uuid, p_action text, p_new_date date, p_view_day date, p_today date, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE old_day text; planner text; ranks jsonb; dates jsonb; history jsonb; entry jsonb;
BEGIN
 IF NOT orbit_core.validate_leading_trail(p_activity,p_persona,p_actor,p_person,p_action,p_new_date,p_view_day,p_today,p_reason) THEN RAISE EXCEPTION 'Invalid trail transition' USING ERRCODE='22023'; END IF;
 old_day:=p_activity->'planDate'->>p_person::text;
 history:=coalesce(p_activity->'planHistory','[]'::jsonb);
 SELECT h->>'by' INTO planner FROM jsonb_array_elements(history) WITH ORDINALITY t(h,ord) WHERE h->>'person'=p_person::text AND h->>'date'=old_day AND coalesce(h->>'by','')<>'' AND h->>'action' NOT IN ('returned','declined','reordered') ORDER BY ord DESC LIMIT 1;
 planner:=coalesce(planner,p_activity->>'assignedBy',p_activity->>'createdBy',p_person::text);
 SELECT coalesce(jsonb_object_agg(key,value),'{}'::jsonb) INTO ranks FROM jsonb_each(coalesce(p_activity->'planOrder','{}'::jsonb)) WHERE left(key,length(p_person::text)+1)<>p_person::text||'|';
 dates:=coalesce(p_activity->'planDate','{}'::jsonb);
 IF p_action IN ('planned','deferred') THEN dates:=dates||jsonb_build_object(p_person::text,p_new_date); ELSE dates:=dates-p_person::text; END IF;
 entry:=jsonb_build_object('id',gen_random_uuid(),'person',p_person,'by',p_actor,'action',p_action,'date',CASE WHEN p_action IN ('planned','deferred') THEN p_new_date ELSE NULL END,'at',clock_timestamp());
 IF p_action<>'planned' THEN entry:=entry||jsonb_build_object('planner',planner,'fromDate',old_day,'reason',coalesce(nullif(btrim(p_reason),''),CASE WHEN p_action='restored' THEN 'Original work dates restored; early preparation override removed' WHEN p_action='returned' THEN 'Returned to future work pool' ELSE 'Deferred to a later day' END)); END IF;
 RETURN p_activity||jsonb_build_object('planDate',dates,'planOrder',ranks,'planHistory',history||jsonb_build_array(entry));
END $function$
;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;
