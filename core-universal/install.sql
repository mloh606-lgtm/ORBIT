-- Core 6 portable choreography rules; no production tables or authentication.
CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.choreography_ranked_queue(p_activities jsonb, p_person text, p_day date, p_natural boolean DEFAULT false)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
SELECT coalesce(array_agg(id ORDER BY CASE WHEN NOT p_natural THEN saved_day END DESC NULLS LAST, CASE WHEN NOT p_natural THEN saved_rank END ASC NULLS LAST, CASE WHEN p_natural OR saved_day IS NULL THEN score END, CASE WHEN p_natural OR saved_day IS NULL THEN timing END, CASE WHEN p_natural THEN ord END, id COLLATE "C"),ARRAY[]::text[]) FROM (
SELECT a->>'id' id,ord,s.rank_day saved_day,s.rank_value saved_rank, CASE WHEN a->'blocked'='true'::jsonb THEN 7 WHEN a->>'priority'='Critical' THEN 0 WHEN a->>'date'<p_day::text THEN 1 WHEN a->>'priority'='High' THEN 2 WHEN a->>'priority'='Normal' THEN 3 ELSE 4 END score,coalesce(a->>'date','undefined')||' '||coalesce(nullif(a->>'time',''),'99:99') timing
FROM jsonb_array_elements(p_activities) WITH ORDINALITY t(a,ord)
LEFT JOIN LATERAL (SELECT substring(key from length(p_person)+2) AS rank_day,(value #>> '{}')::numeric AS rank_value FROM jsonb_each(CASE WHEN jsonb_typeof(a->'planOrder')='object' THEN a->'planOrder' ELSE '{}'::jsonb END) WHERE left(key,length(p_person)+1)=p_person||'|' AND substring(key from length(p_person)+2) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' AND substring(key from length(p_person)+2)<=p_day::text AND jsonb_typeof(value)='number' ORDER BY key DESC LIMIT 1) s ON true
WHERE (a->>'ownerId'=p_person OR a->>'coLeadId'=p_person OR (coalesce(a->>'ownerId','')='' AND a->>'createdBy'=p_person)) AND trim(coalesce(a->>'status','')) !~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND trim(coalesce(a->>'stage','')) !~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND ((coalesce(a->>'date','')<>'' AND a->>'date'<=p_day::text) OR (coalesce(a->'planDate'->>p_person,'')<>'' AND a->'planDate'->>p_person<=p_day::text))
) t
$function$
;

CREATE OR REPLACE FUNCTION orbit_core.valid_choreography_move(p_before text[], p_after text[], p_activity text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
SELECT coalesce(p_activity IS NOT NULL AND cardinality(p_before) BETWEEN 1 AND 1000 AND cardinality(p_before)=cardinality(p_after) AND array_position(p_before,NULL) IS NULL AND array_position(p_after,NULL) IS NULL AND cardinality(p_before)=(SELECT count(DISTINCT x) FROM unnest(p_before) x) AND cardinality(p_after)=(SELECT count(DISTINCT x) FROM unnest(p_after) x) AND p_activity=ANY(p_before) AND p_activity=ANY(p_after) AND array_remove(p_before,p_activity)=array_remove(p_after,p_activity),false)
$function$
;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;

-- Standalone choreography eligibility. Trusted adapter supplies persona and canonical People IDs.
-- Activity ownerId, coLeadId, createdBy and assignedBy must be canonical UUID strings.
CREATE OR REPLACE FUNCTION orbit_core.can_choreograph_activity(p_persona text,p_actor uuid,p_person uuid,p_activity jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $function$
SELECT coalesce(p_persona IN ('admin','lead','pm','member') AND p_actor IS NOT NULL AND p_person IS NOT NULL AND (p_activity->>'ownerId'=p_person::text OR p_activity->>'coLeadId'=p_person::text OR (coalesce(p_activity->>'ownerId','')='' AND p_activity->>'createdBy'=p_person::text)) AND coalesce(p_activity->>'status','') !~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND coalesce(p_activity->>'stage','') !~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND (p_persona='admin' OR p_actor=p_person OR p_activity->>'createdBy'=p_actor::text OR p_activity->>'assignedBy'=p_actor::text),false)
$function$;
REVOKE ALL ON FUNCTION orbit_core.can_choreograph_activity(text,uuid,uuid,jsonb) FROM PUBLIC;

-- Standalone Nudge rules. Trusted adapter supplies canonical People IDs and persona.
CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.can_send_activity_nudge(p_activity jsonb, p_persona text, p_actor uuid)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ SELECT coalesce(p_persona IN ('admin','lead','pm','member') AND p_actor IS NOT NULL AND (p_persona='admin' OR p_activity->>'createdBy'=p_actor::text OR p_activity->>'assignedBy'=p_actor::text),false) $function$
;

CREATE OR REPLACE FUNCTION orbit_core.nudge_effective_release(p_event jsonb)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$ SELECT greatest((p_event->>'at')::timestamptz,(p_event->>'availableAt')::timestamptz) $function$
;

CREATE OR REPLACE FUNCTION orbit_core.nudge_kind(p_kind text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ SELECT CASE WHEN p_kind IN ('Focus','Unblock','Momentum','Anticipate','Reconnect','Assist','Decide','Reflect') THEN p_kind ELSE 'Focus' END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.nudge_recipient_eligible(p_activity jsonb, p_recipient uuid)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ SELECT coalesce(p_recipient IS NOT NULL AND (p_activity->>'ownerId'=p_recipient::text OR p_activity->>'coLeadId'=p_recipient::text OR (coalesce(p_activity->>'ownerId','')='' AND p_activity->>'createdBy'=p_recipient::text)),false) $function$
;

CREATE OR REPLACE FUNCTION orbit_core.nudge_release_at(p_day date, p_deadline date, p_now timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$ BEGIN IF p_now IS NULL THEN RAISE EXCEPTION 'Missing clock' USING ERRCODE='22023'; END IF; IF p_day IS NULL THEN RETURN p_now; END IF; IF p_deadline IS NULL OR p_day<(p_now AT TIME ZONE 'Asia/Kuala_Lumpur')::date OR p_day>p_deadline THEN RAISE EXCEPTION 'Invalid Early Nudge day' USING ERRCODE='22023'; END IF; RETURN (p_day+time '09:00') AT TIME ZONE 'Asia/Kuala_Lumpur'; END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.nudge_standard_blocked(p_events jsonb, p_recipient uuid, p_now timestamp with time zone)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$ SELECT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p_events,'[]')) e WHERE e->>'to'=p_recipient::text AND (coalesce(e->>'seen','false')<>'true' OR orbit_core.nudge_effective_release(e)>p_now-interval '24 hours')) $function$
;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;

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

CREATE OR REPLACE FUNCTION orbit_core.build_activity_nudge(p_activity jsonb, p_actor uuid, p_recipient uuid, p_kind text, p_reason text, p_accountability boolean, p_day date, p_now timestamp with time zone, p_timezone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE k text; reason text; release_at timestamptz;
BEGIN
 IF NOT orbit_core.nudge_recipient_eligible(p_activity,p_recipient) OR p_actor IS NULL THEN RAISE EXCEPTION 'Invalid Nudge participant' USING ERRCODE='42501'; END IF;
 IF coalesce(p_activity->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_activity->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity closed' USING ERRCODE='42501'; END IF;
 k:=orbit_core.nudge_kind(p_kind);
 release_at:=orbit_core.nudge_release_at(p_day,(p_activity->>'date')::date,p_now,p_timezone);
 IF orbit_core.nudge_standard_blocked(p_activity->'nudges',p_recipient,p_now) THEN RAISE EXCEPTION 'A Nudge is pending or sent in the last 24 hours'; END IF;
 reason:=left(btrim(coalesce(nullif(p_reason,''),CASE k WHEN 'Focus' THEN 'This work may deserve earlier attention.' WHEN 'Unblock' THEN 'Review whether a blocker or dependency can be resolved.' WHEN 'Momentum' THEN 'Consider the next small step towards completion.' WHEN 'Anticipate' THEN 'Consider preparing for the upcoming deadline.' WHEN 'Reconnect' THEN 'Consider whether a customer follow-up is useful.' WHEN 'Assist' THEN 'Consider whether a colleague needs help.' WHEN 'Decide' THEN 'Consider whether a decision is needed to move this work forward.' ELSE 'Consider whether this activity still belongs in your current plan.' END)),280);
 RETURN jsonb_build_object('id',gen_random_uuid(),'to',p_recipient,'from',p_actor,'at',p_now,'availableAt',release_at,'seen',false,'kind',k,'accountability',coalesce(p_accountability,false),'reason',reason);
END $function$
;

CREATE OR REPLACE FUNCTION orbit_core.build_executive_nudge(p_activity jsonb, p_actor uuid, p_kind text, p_message text, p_mode text, p_source text, p_now timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE recipient uuid; pending boolean; recent boolean;
BEGIN
IF p_kind IS NULL OR p_kind NOT IN ('Update','Verify','Focus') OR p_mode IS NULL OR p_mode NOT IN ('standard','custom','nudge_override') OR (p_mode<>'standard' AND p_kind<>'Focus') OR length(btrim(coalesce(p_message,''))) NOT BETWEEN 1 AND 2000 OR p_source IS NULL OR p_source NOT IN ('FOREWARD','ORBIT','TALENT_HIVE') OR p_now IS NULL OR p_actor IS NULL THEN RAISE EXCEPTION 'Invalid executive Nudge' USING ERRCODE='22023'; END IF;
IF coalesce(p_activity->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_activity->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity closed' USING ERRCODE='42501'; END IF;
recipient:=coalesce(nullif(p_activity->>'ownerId',''),p_activity->>'createdBy')::uuid;
IF NOT orbit_core.nudge_recipient_eligible(p_activity,recipient) THEN RAISE EXCEPTION 'No accountable recipient' USING ERRCODE='42501'; END IF;
SELECT coalesce(bool_or(coalesce(x->>'seen','false')<>'true'),false),coalesce(bool_or(orbit_core.nudge_effective_release(x)>p_now-interval '24 hours'),false) INTO pending,recent FROM jsonb_array_elements(coalesce(p_activity->'nudges','[]')) x WHERE x->>'to'=recipient::text;
IF p_mode='standard' AND (pending OR recent) THEN RAISE EXCEPTION 'A Nudge is pending or was sent within 24 hours'; END IF;
RETURN jsonb_build_object('event',jsonb_build_object('id',gen_random_uuid(),'to',recipient,'from',p_actor,'at',p_now,'availableAt',p_now,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source',p_source,'sendMode',p_mode),'pending',pending,'recent',recent);
END $function$
;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;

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

CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.cookie_transition_event(st text, old_status text, units integer, old_quarters integer)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
SELECT case when st='Cancelled' then 'Cancelled' when st='Done' and old_status<>'Done' then 'Completed' when old_status='Cancelled' then 'Reopened' when units<old_quarters then 'Bite lost' when units>old_quarters then 'Recovered' else 'Condition changed' end
$function$
;

CREATE OR REPLACE FUNCTION orbit_core.cookie_reconciliation_events(p_old_exists boolean, p_old_member uuid, p_old_quarters integer, p_old_status text, p_old_reasons text[], p_member uuid, p_quarters integer, p_status text, p_reasons text[], p_opening boolean, p_removed boolean DEFAULT false)
 RETURNS TABLE(event_order integer, member_id uuid, event text, delta_quarters integer, reason text)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 WITH changes AS (
 SELECT orbit_core.cookie_transition_event(p_status,p_old_status,p_quarters,p_old_quarters) evt
 WHERE p_old_exists AND (p_old_quarters<>p_quarters OR p_old_status<>p_status OR p_old_reasons<>p_reasons)
 )
 SELECT 1,p_old_member,'Removed',-p_old_quarters,'Activity removed from workspace; history retained' WHERE p_removed AND p_old_exists
 UNION ALL
 SELECT 1,p_member,CASE WHEN p_opening THEN 'Opening balance' ELSE 'Assigned' END,CASE WHEN p_opening THEN p_quarters ELSE 4 END,CASE WHEN p_opening THEN 'Existing commitment at ledger launch; no historical events inferred' ELSE 'Activity added' END WHERE NOT p_removed AND NOT p_old_exists AND p_status<>'Cancelled'
 UNION ALL
 SELECT 2,p_member,'Bite lost',p_quarters-4,array_to_string(p_reasons,'; ') WHERE NOT p_removed AND NOT p_old_exists AND p_status<>'Cancelled' AND NOT p_opening AND p_quarters<4
 UNION ALL
 SELECT 1,p_old_member,'Transfer out',-p_old_quarters,'Reassigned' WHERE NOT p_removed AND p_old_exists AND p_old_member<>p_member
 UNION ALL
 SELECT 2,p_member,'Transfer in',p_old_quarters,'Reassigned' WHERE NOT p_removed AND p_old_exists AND p_old_member<>p_member
 UNION ALL
 SELECT 3,p_member,evt,p_quarters-p_old_quarters,coalesce(nullif(array_to_string(p_reasons,'; '),''),CASE WHEN evt='Recovered' THEN 'Previous condition cleared: '||array_to_string(p_old_reasons,'; ') ELSE evt END) FROM changes WHERE NOT p_removed
 ORDER BY 1
 $function$
;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;

CREATE SCHEMA IF NOT EXISTS orbit_core;
CREATE OR REPLACE FUNCTION orbit_core.cookie_date(v text)
 RETURNS date
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$begin return v::date; exception when others then return null; end$function$
;

CREATE OR REPLACE FUNCTION orbit_core.cookie_time(v text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$begin return v::timestamptz; exception when others then return null; end$function$
;

CREATE OR REPLACE FUNCTION orbit_core.cookie_activity_condition(a jsonb, t timestamp with time zone, p_timezone text)
 RETURNS TABLE(cookie_status text, cookie_reasons text[], cookie_quarters integer)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE n jsonb; st text; reasons text[]; units int; due date; d date:=(t at time zone p_timezone)::date; pending boolean; stalled boolean;
BEGIN
st:=case when a->>'status'='Cancelled' or a->>'stage'='Cancelled' then 'Cancelled' when a->>'status'='Done' or a->>'stage'='Done' then 'Done' else 'Open' end;
 reasons:='{}';pending:=false;stalled:=false;due:=orbit_core.cookie_date(a->>'date');
 if st='Open' then
 if due<d then reasons:=array_append(reasons,'Nucleus Date missed');if d-due>=3 then reasons:=array_append(reasons,'Three or more days overdue');end if;end if;
 for n in select value from jsonb_array_elements(case when jsonb_typeof(a->'nudges')='array' then a->'nudges' else '[]'::jsonb end) loop
 if n->'accountability'='true'::jsonb and (n->>'to'=a->>'ownerId' or n->>'to'=a->>'coLeadId' or (coalesce(a->>'ownerId','')='' and n->>'to'=a->>'createdBy')) and coalesce(n->>'response','')<>'dismiss' then
 if coalesce(n->'seen','false'::jsonb)='false'::jsonb and t>=greatest(orbit_core.cookie_time(n->>'at'),orbit_core.cookie_time(n->>'availableAt'))+interval '24 hours' and t>=coalesce(orbit_core.cookie_time(n->>'snoozeUntil'),'-infinity'::timestamptz) then pending:=true;end if;
 if n->>'response'='accept' and t>=orbit_core.cookie_time(n->>'seenAt')+interval '24 hours' and (case when coalesce(a->>'progress','')~'^[0-9]+(\.[0-9]+)?$' then (a->>'progress')::numeric else 0 end)<=(case when coalesce(n->>'progressAtAcceptance','')~'^[0-9]+(\.[0-9]+)?$' then (n->>'progressAtAcceptance')::numeric else 0 end) then stalled:=true;end if;
 end if;end loop;
 if pending then reasons:=array_append(reasons,'Accountability check-in unanswered');end if;if stalled then reasons:=array_append(reasons,'Accepted check-in without recorded progress');end if;
 end if;
 units:=case when st='Cancelled' then 0 else 4-cardinality(reasons) end;
RETURN QUERY SELECT st,reasons,units;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_core.valid_capacity_baseline(p_revision bigint,p_days integer,p_points numeric,p_recovery integer) RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$ SELECT coalesce(p_revision IS NOT NULL AND p_days BETWEEN 1 AND 365 AND p_points BETWEEN 1 AND 10000 AND p_recovery BETWEEN 0 AND 100,false) $$;
REVOKE ALL ON SCHEMA orbit_core FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core FROM PUBLIC;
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
