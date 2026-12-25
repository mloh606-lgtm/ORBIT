-- install.sql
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

-- adapters/install.sql
CREATE SCHEMA IF NOT EXISTS orbit_core_adapter;
CREATE OR REPLACE FUNCTION orbit_core_adapter.people_id(p_subsidiary uuid,p_slot text) RETURNS uuid LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE result uuid;
BEGIN
IF p_subsidiary IS NULL OR p_slot IS NULL OR p_slot !~ '^m[0-9]+$' THEN RAISE EXCEPTION 'Invalid scoped identity' USING ERRCODE='22023'; END IF;
SELECT i.people_id INTO STRICT result FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND 'm'||m.member_slot=p_slot;
IF result IS NULL THEN RAISE EXCEPTION 'Unmapped People identity' USING ERRCODE='22023'; END IF;
RETURN result;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_identity(p_subsidiary uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_activity;
BEGIN
IF p_subsidiary IS NULL OR jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid activity contract' USING ERRCODE='22023'; END IF;
FOREACH k IN ARRAY ARRAY['ownerId','coLeadId','createdBy','assignedBy'] LOOP
v:=a->>k;
IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.people_id(p_subsidiary,v)::text)); END IF;
END LOOP;
RETURN a;
END $f$;
REVOKE ALL ON SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.map_event(p_sid uuid,p_event jsonb,p_fields text[]) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.people_id(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.people_id(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
RETURN a;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_deep_identity(p_sid uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb:=orbit_core_adapter.activity_identity(p_sid,p_activity); k text; fields text[]; mapped jsonb;
BEGIN
IF jsonb_typeof(a->'completion')='object' THEN a:=jsonb_set(a,ARRAY['completion'],orbit_core_adapter.map_event(p_sid,a->'completion',ARRAY['by','to'])); END IF;
FOREACH k IN ARRAY ARRAY['nudges','completionHistory','planHistory','reopenHistory'] LOOP
IF jsonb_typeof(a->k)='array' THEN
fields:=CASE k WHEN 'nudges' THEN ARRAY['from','to'] WHEN 'planHistory' THEN ARRAY['by','person','planner'] ELSE ARRAY['by','to'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO mapped FROM jsonb_array_elements(a->k) WITH ORDINALITY z(e,ord);
a:=jsonb_set(a,ARRAY[k],mapped);
END IF;
END LOOP;
IF jsonb_typeof(a->'planDate')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,key)::text,value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planDate'); a:=jsonb_set(a,ARRAY['planDate'],mapped); END IF;
IF jsonb_typeof(a->'planOrder')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|')),value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planOrder'); a:=jsonb_set(a,ARRAY['planOrder'],mapped); END IF;
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.member_slot(p_subsidiary uuid,p_id text) RETURNS text LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE result text;
BEGIN
IF p_subsidiary IS NULL OR p_id IS NULL THEN RAISE EXCEPTION 'Invalid scoped identity' USING ERRCODE='22023'; END IF;
SELECT 'm'||m.member_slot INTO STRICT result FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND i.people_id=p_id::uuid;
IF result IS NULL THEN RAISE EXCEPTION 'Unmapped member slot' USING ERRCODE='22023'; END IF;
RETURN result;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_legacy_identity(p_subsidiary uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_activity;
BEGIN
IF p_subsidiary IS NULL OR jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid activity contract' USING ERRCODE='22023'; END IF;
FOREACH k IN ARRAY ARRAY['ownerId','coLeadId','createdBy','assignedBy'] LOOP
v:=a->>k;
IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.member_slot(p_subsidiary,v)::text)); END IF;
END LOOP;
RETURN a;
END $f$;
REVOKE ALL ON SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_core_adapter.map_legacy_event(p_sid uuid,p_event jsonb,p_fields text[]) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.member_slot(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.member_slot(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
RETURN a;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_deep_legacy_identity(p_sid uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb:=orbit_core_adapter.activity_legacy_identity(p_sid,p_activity); k text; fields text[]; mapped jsonb;
BEGIN
IF jsonb_typeof(a->'completion')='object' THEN a:=jsonb_set(a,ARRAY['completion'],orbit_core_adapter.map_legacy_event(p_sid,a->'completion',ARRAY['by','to'])); END IF;
FOREACH k IN ARRAY ARRAY['nudges','completionHistory','planHistory','reopenHistory'] LOOP
IF jsonb_typeof(a->k)='array' THEN
fields:=CASE k WHEN 'nudges' THEN ARRAY['from','to'] WHEN 'planHistory' THEN ARRAY['by','person','planner'] ELSE ARRAY['by','to'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO mapped FROM jsonb_array_elements(a->k) WITH ORDINALITY z(e,ord);
a:=jsonb_set(a,ARRAY[k],mapped);
END IF;
END LOOP;
IF jsonb_typeof(a->'planDate')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.member_slot(p_sid,key)::text,value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planDate'); a:=jsonb_set(a,ARRAY['planDate'],mapped); END IF;
IF jsonb_typeof(a->'planOrder')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.member_slot(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|')),value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planOrder'); a:=jsonb_set(a,ARRAY['planOrder'],mapped); END IF;
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.actor_context(p_subsidiary uuid,p_permission text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $f$
DECLARE a record; pid uuid;
BEGIN
SELECT * INTO STRICT a FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
pid:=orbit_core_adapter.people_id(p_subsidiary,'m'||a.member_slot);
IF p_permission IS NOT NULL THEN
IF p_permission NOT IN ('foreward','executive_nudge','nudge_override','intray_submission','attention') THEN RAISE EXCEPTION 'Invalid authority' USING ERRCODE='22023'; END IF;
IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,p_permission) THEN RAISE EXCEPTION 'Assigned authority required' USING ERRCODE='42501'; END IF;
END IF;
RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'people_id',pid,'persona',a.persona);
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.nudge_actor_context(p_subsidiary uuid,p_mode text) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $f$
DECLARE a jsonb;
BEGIN
IF p_mode IS NULL OR p_mode NOT IN ('standard','custom','nudge_override') THEN RAISE EXCEPTION 'Invalid Nudge mode' USING ERRCODE='22023'; END IF;
a:=orbit_core_adapter.actor_context(p_subsidiary,'executive_nudge');
PERFORM orbit_tenant_internal.require_nudge_authority(p_subsidiary,p_mode);
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.plan_activity(p_sid uuid,p_revision bigint,p_activity text,p_day date) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE a jsonb; w record; original jsonb; converted jsonb; changed jsonb; idx bigint; today date;
BEGIN
a:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord-1 INTO STRICT original,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
converted:=orbit_core_adapter.activity_deep_identity(p_sid,original);
today:=(statement_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
changed:=orbit_core.leading_trail_transition(converted,a->>'persona',(a->>'people_id')::uuid,(a->>'people_id')::uuid,'planned',p_day,today,today,'');
changed:=orbit_core_adapter.activity_deep_legacy_identity(p_sid,changed);
RETURN orbit_tenant_internal.persist_validated_workspace(p_sid,p_revision,jsonb_set(w.payload,ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.plan_activity(uuid,bigint,text,date) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.transition_activity(p_sid uuid,p_revision bigint,p_activity text,p_day date,p_action text,p_view date,p_reason text) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE a jsonb; w record; original jsonb; converted jsonb; changed jsonb; idx bigint; today date;
BEGIN
a:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord-1 INTO STRICT original,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
converted:=orbit_core_adapter.activity_deep_identity(p_sid,original);
today:=(statement_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
changed:=orbit_core.leading_trail_transition(converted,a->>'persona',(a->>'people_id')::uuid,(a->>'people_id')::uuid,p_action,p_day,p_view,today,p_reason);
changed:=orbit_core_adapter.activity_deep_legacy_identity(p_sid,changed);
RETURN orbit_tenant_internal.persist_validated_workspace(p_sid,p_revision,jsonb_set(w.payload,ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.transition_activity(uuid,bigint,text,date,text,date,text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.move_ranked_activity(p_sid uuid,p_revision bigint,p_person uuid,p_day date,p_activity text,p_ids text[]) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE actor jsonb; w record; a jsonb; idx bigint; movement jsonb; activities jsonb; result jsonb; k text; n bigint; slot text;
BEGIN
actor:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT jsonb_agg(orbit_core_adapter.activity_deep_identity(p_sid,e) ORDER BY ord) INTO activities FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord);
movement:=orbit_core.validate_ranked_choreography_move(activities,actor->>'persona',(actor->>'people_id')::uuid,p_person,p_day,p_activity,p_ids);
IF movement->>'fromRank'=movement->>'rank' THEN RETURN w.revision; END IF;
k:=p_person::text||'|'||p_day::text; result:=orbit_core_adapter.canonical_workspace_payload(p_sid,w.payload);
FOR a,idx IN SELECT e,ord FROM jsonb_array_elements(activities) WITH ORDINALITY z(e,ord) WHERE e->>'id'=ANY(p_ids) LOOP
a:=a||jsonb_build_object('planOrder',coalesce(a->'planOrder','{}')||jsonb_build_object(k,array_position(p_ids,a->>'id')-1));
IF a->>'id'=p_activity THEN a:=a||jsonb_build_object('planHistory',coalesce(a->'planHistory','[]')||jsonb_build_array(movement||jsonb_build_object('id',gen_random_uuid(),'action','reordered','person',p_person,'date',p_day,'by',actor->>'people_id','at',clock_timestamp()))); END IF;
result:=jsonb_set(result,ARRAY['activities',(idx-1)::text],a,false);
END LOOP;
n:=orbit_core_adapter.persist_canonical_workspace(p_sid,w.revision,result);
slot:=orbit_core_adapter.member_slot(p_sid,p_person::text);
PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'activity_queue_reordered',jsonb_build_object('subsidiary_id',p_sid,'person',slot,'activity_id',p_activity,'date',p_day,'revision',n));
RETURN n;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.move_ranked_activity(uuid,bigint,uuid,date,text,text[]) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.send_executive_nudge(p_subsidiary uuid, p_revision bigint, p_activity text, p_kind text, p_message text, p_mode text, p_source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY INVOKER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; idx bigint; built jsonb; e jsonb; recipient text; n bigint; legacy boolean; canonical jsonb;
BEGIN
SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
PERFORM orbit_core_adapter.nudge_actor_context(p_subsidiary,p_mode);
SELECT status='legacy' INTO STRICT legacy FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary;
IF legacy AND actor.persona<>'admin' THEN RAISE EXCEPTION 'Existing NexPipo administrator restriction' USING ERRCODE='42501'; END IF;
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT x,ord INTO STRICT a,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_activity;
built:=orbit_core.build_executive_nudge(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),orbit_core_adapter.people_id(p_subsidiary,'m'||actor.member_slot),p_kind,p_message,p_mode,p_source,clock_timestamp());
e:=orbit_core_adapter.map_legacy_event(p_subsidiary,built->'event',ARRAY['from','to']); recipient:=e->>'to';
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=recipient FOR SHARE OF m,i) THEN RAISE EXCEPTION 'No active accountable recipient' USING ERRCODE='42501'; END IF;
IF legacy THEN INSERT INTO orbit_private.nudge_write_permit VALUES(txid_current(),auth.uid(),p_activity,e); END IF;
canonical:=orbit_core_adapter.canonical_workspace_payload(p_subsidiary,w.payload);
n:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,jsonb_set(canonical,ARRAY['activities',(idx-1)::text,'nudges'],coalesce(canonical->'activities'->((idx-1)::int)->'nudges','[]')||jsonb_build_array(built->'event'),true));
IF legacy THEN DELETE FROM orbit_private.nudge_write_permit p WHERE p.tx=txid_current() AND p.actor=auth.uid(); END IF;
PERFORM orbit_tenant_internal.record_subsidiary_audit(actor.email,'executive_nudge_send',jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'nudge_id',e->>'id','revision',n,'mode',p_mode));
RETURN jsonb_build_object('id',e->>'id','revision',n,'subsidiary_id',p_subsidiary,'pending',built->'pending','recent',built->'recent');
END $function$
;
REVOKE ALL ON FUNCTION orbit_core_adapter.send_executive_nudge(uuid,bigint,text,text,text,text,text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.respond_nudge(p_sid uuid,p_revision bigint,p_activity text,p_event text,p_choice text) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE actor jsonb; w record; a jsonb; b jsonb; idx bigint; n bigint; stamp timestamptz:=clock_timestamp();
BEGIN
actor:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord INTO STRICT a,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
b:=orbit_core_adapter.activity_deep_identity(p_sid,a);
IF p_choice='ack' THEN b:=orbit_core.simple_nudge_acknowledgement(b,(actor->>'people_id')::uuid,p_event,stamp);
ELSE b:=orbit_core.activity_nudge_response(b,(actor->>'people_id')::uuid,p_event,p_choice,stamp,'Asia/Kuala_Lumpur'); END IF;
IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_sid AND status='legacy') THEN INSERT INTO orbit_tenant_internal.nudge_response_permits VALUES(txid_current(),auth.uid(),p_activity,a,orbit_core_adapter.activity_deep_legacy_identity(p_sid,b)); END IF;
n:=orbit_core_adapter.persist_canonical_workspace(p_sid,w.revision,jsonb_set(orbit_core_adapter.canonical_workspace_payload(p_sid,w.payload),ARRAY['activities',(idx-1)::text],b,false));
DELETE FROM orbit_tenant_internal.nudge_response_permits p WHERE p.tx=txid_current() AND p.actor=auth.uid() AND p.activity=p_activity;
PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'activity_nudge_respond',jsonb_build_object('subsidiary_id',p_sid,'activity_id',p_activity,'nudge_id',p_event,'revision',n));
RETURN n;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.respond_nudge(uuid,bigint,text,text,text) FROM PUBLIC,anon,authenticated;

CREATE TABLE IF NOT EXISTS orbit_tenant_internal.historical_completion_evidence(subsidiary_id uuid NOT NULL,activity_id text NOT NULL,creator_people_id uuid NOT NULL,source_revision bigint NOT NULL,source_kind text NOT NULL,evidence jsonb NOT NULL,PRIMARY KEY(subsidiary_id,activity_id));
ALTER TABLE orbit_tenant_internal.historical_completion_evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.historical_completion_evidence FROM PUBLIC,anon,authenticated;
INSERT INTO orbit_tenant_internal.historical_completion_evidence
SELECT r.subsidiary_id,r.record_id,i.people_id,h.revision,h.source_kind,jsonb_build_object('id',x->>'id','status',x->'status','stage',x->'stage','createdBy',x->'createdBy')
FROM orbit_tenant_internal.operational_records r JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=r.subsidiary_id AND 'm'||m.member_slot=r.body->>'createdBy' JOIN orbit_tenant_internal.identities i USING(email)
JOIN orbit_tenant_internal.unified_recovery_history h ON h.source_kind='legacy' AND h.workspace_key='main' AND h.subsidiary_id IS NULL AND h.revision=332 AND h.protected
CROSS JOIN LATERAL jsonb_array_elements(h.payload->'activities') x
WHERE r.collection='activities' AND orbit_tenant_internal.has_historical_completion(r.subsidiary_id,r.body) AND x->>'id'=r.record_id AND x->'createdBy' IS NOT DISTINCT FROM r.body->'createdBy' AND (x->>'status'='Done' OR x->>'stage'='Done') AND coalesce(x->'completion'->>'id','')='' ON CONFLICT (subsidiary_id,activity_id) DO NOTHING;
DO $t$ BEGIN IF (SELECT count(*) FROM orbit_tenant_internal.historical_completion_evidence)<>42 THEN RAISE EXCEPTION 'Evidence count mismatch'; END IF; END $t$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.has_historical_completion(p_subsidiary uuid,p_activity jsonb) RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $f$
SELECT coalesce(p_activity->'completion'->>'id','')='' AND (coalesce(p_activity->>'status'='Done',false) OR coalesce(p_activity->>'stage'='Done',false)) AND EXISTS(SELECT 1 FROM orbit_tenant_internal.historical_completion_evidence e JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=e.subsidiary_id AND 'm'||m.member_slot=p_activity->>'createdBy' JOIN orbit_tenant_internal.identities i ON i.email=m.email AND i.people_id=e.creator_people_id WHERE e.subsidiary_id=p_subsidiary AND e.activity_id=p_activity->>'id')
$f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.has_historical_completion(uuid,jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_activity_internal.memory_actor_guard_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE pid uuid;
BEGIN
IF new.kind NOT IN ('Activity created','Checklist updated','Completion submitted','Progress update') THEN RETURN new; END IF;
IF new.actor_slot IS NULL OR new.actor_slot !~ '^m[0-9]+$' THEN RETURN new; END IF;
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
WHERE m.subsidiary_id=new.subsidiary_id AND 'm'||m.member_slot=new.actor_slot AND (m.created_at<=new.created_at OR (m.created_at IS NULL AND m.active AND m.persona<>'observer' AND i.auth_user_id=auth.uid() AND lower(i.email)=lower(auth.jwt()->>'email') AND new.actor_people_id=i.people_id AND new.created_at>=transaction_timestamp() AND new.created_at<=clock_timestamp()));
IF pid IS NULL OR (new.actor_people_id IS NOT NULL AND new.actor_people_id<>pid) THEN RAISE EXCEPTION 'Operational event People identity mismatch' USING ERRCODE='42501'; END IF;
new.actor_people_id:=pid; RETURN new;
END $f$;
REVOKE ALL ON FUNCTION orbit_activity_internal.memory_actor_guard_v1() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.lifecycle(p_subsidiary uuid, p_expected_revision bigint, p_activity text, p_token uuid, p_action text, p_patch jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; pos bigint; mid text; elevated boolean; creator boolean; owner boolean; closed boolean; event jsonb; new_owner text; new_revision bigint; stage text; events jsonb; ev jsonb; target text;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
 SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_expected_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 IF p_patch IS NULL OR jsonb_typeof(p_patch)<>'object' OR p_action IS NULL THEN RAISE EXCEPTION 'Invalid activity command' USING ERRCODE='22023';END IF;
 SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=p_activity;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read l WHERE l.subsidiary_id=p_subsidiary AND l.activity_id=p_activity AND l.holder_uid=auth.uid() AND l.holder_slot=actor.member_slot AND l.tab_token=p_token AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_REQUIRED' USING ERRCODE='42501';END IF;
 elevated:=actor.persona IN ('admin','lead','pm');creator:=mid IS NOT DISTINCT FROM a->>'createdBy';owner:=mid IS NOT DISTINCT FROM coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
 closed:=coalesce(a->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(a->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$';
 IF p_action='edit' AND (creator OR elevated) AND NOT closed THEN
 IF p_patch='{}' OR p_patch-ARRAY['title','notes','priority','date','time','type','location','projectId']<>'{}' THEN RAISE EXCEPTION 'Invalid edit fields' USING ERRCODE='22023';END IF;
 IF p_patch?'title' THEN IF jsonb_typeof(p_patch->'title')<>'string' OR length(btrim(p_patch->>'title')) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'Invalid title' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('title',btrim(p_patch->>'title'));END IF;
 IF p_patch?'notes' THEN IF jsonb_typeof(p_patch->'notes')<>'string' OR length(p_patch->>'notes')>4000 THEN RAISE EXCEPTION 'Invalid notes' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('notes',p_patch->>'notes');END IF;
 IF p_patch?'priority' THEN IF jsonb_typeof(p_patch->'priority')<>'string' OR p_patch->>'priority' NOT IN ('Low','Normal','High','Critical') THEN RAISE EXCEPTION 'Invalid priority' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('priority',p_patch->>'priority');END IF;
 IF p_patch?'date' THEN IF jsonb_typeof(p_patch->'date')<>'string' OR p_patch->>'date'!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN RAISE EXCEPTION 'Invalid date' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('date',(p_patch->>'date')::date);END IF;
 IF p_patch?'time' THEN IF jsonb_typeof(p_patch->'time') IS DISTINCT FROM 'string' OR (p_patch->>'time'<>'' AND p_patch->>'time'!~'^([01][0-9]|2[0-3]):[0-5][0-9]$') THEN RAISE EXCEPTION 'Invalid time' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('time',p_patch->>'time');END IF;
 IF p_patch?'type' THEN IF jsonb_typeof(p_patch->'type') IS DISTINCT FROM 'string' OR p_patch->>'type' NOT IN ('To-do','Meeting','Call','Follow-up','Deadline') THEN RAISE EXCEPTION 'Invalid type' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('type',p_patch->>'type');END IF;
 IF p_patch?'location' THEN IF jsonb_typeof(p_patch->'location') IS DISTINCT FROM 'string' OR length(p_patch->>'location')>500 THEN RAISE EXCEPTION 'Invalid location' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('location',p_patch->>'location');END IF;
 IF p_patch?'projectId' THEN
 IF jsonb_typeof(p_patch->'projectId') IS DISTINCT FROM 'string' OR (p_patch->>'projectId'<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(w.payload->'projects','[]')) p WHERE p->>'id'=p_patch->>'projectId' AND p->>'status'<>'Archived')) THEN RAISE EXCEPTION 'ORBIT_PROJECT_LINK_DENIED' USING ERRCODE='42501';END IF;
 a:=a||jsonb_build_object('projectId',p_patch->>'projectId');END IF;
 ELSIF p_action='assign' AND elevated AND NOT closed THEN
 IF p_patch-ARRAY['ownerId']<>'{}' OR jsonb_typeof(p_patch->'ownerId') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
 new_owner:=p_patch->>'ownerId';
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=new_owner FOR SHARE OF m,i) OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=new_owner) THEN RAISE EXCEPTION 'ORBIT_ASSIGNMENT_DENIED' USING ERRCODE='42501';END IF;
 a:=a||jsonb_build_object('ownerId',new_owner,'assignedBy',mid);
 ELSIF p_action='progress' AND (owner OR mid IS NOT DISTINCT FROM a->>'coLeadId' OR elevated) AND NOT closed THEN
 stage:=p_patch->>'stage';IF p_patch-ARRAY['stage']<>'{}' OR stage IS NULL OR stage NOT IN ('To do','In progress','Review') THEN RAISE EXCEPTION 'Invalid stage' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage',stage,'status',CASE WHEN stage='To do' THEN 'Planned' ELSE 'In progress' END,'progress',CASE stage WHEN 'To do' THEN 0 WHEN 'In progress' THEN 50 ELSE 90 END);
 ELSIF p_action='complete' AND owner AND NOT closed THEN
 IF p_patch-ARRAY['note']<>'{}' OR (p_patch?'note' AND (jsonb_typeof(p_patch->'note')<>'string' OR length(p_patch->>'note')>500)) THEN RAISE EXCEPTION 'Invalid completion note' USING ERRCODE='22023';END IF;
 a:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.complete_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),orbit_core_adapter.people_id(p_subsidiary,mid),p_patch->>'note',clock_timestamp(),gen_random_uuid()));
 ELSIF p_action='reopen' AND creator AND (a->>'status'='Done' OR a->>'stage'='Done') THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid reopen fields' USING ERRCODE='22023';END IF;
 a:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.reopen_completed_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),orbit_core_adapter.people_id(p_subsidiary,mid),clock_timestamp(),gen_random_uuid(),CASE WHEN orbit_tenant_internal.has_historical_completion(p_subsidiary,a) THEN 'historical:'||p_subsidiary::text||':'||p_activity END));
 ELSIF p_action='reopen' AND (creator OR owner OR elevated) AND (a->>'status'='Cancelled' OR a->>'stage'='Cancelled') AND a->>'status' IS DISTINCT FROM 'Done' AND a->>'stage' IS DISTINCT FROM 'Done' THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid reopen fields' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage','To do','status','Planned','progress',0,'reopenHistory',coalesce(a->'reopenHistory','[]')||jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'by',mid,'at',clock_timestamp(),'fromStatus','Cancelled')));
 ELSIF p_action='cancel' AND (creator OR elevated) AND NOT closed THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid cancel fields' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage','Cancelled','status','Cancelled');
 ELSIF p_action='update' AND (creator OR owner OR elevated OR mid IS NOT DISTINCT FROM a->>'coLeadId') THEN
 IF p_patch-ARRAY['text']<>'{}' OR jsonb_typeof(p_patch->'text') IS DISTINCT FROM 'string' OR length(btrim(p_patch->>'text')) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Invalid update' USING ERRCODE='22023';END IF;
 target:=CASE WHEN creator THEN coalesce(nullif(a->>'ownerId',''),mid) ELSE a->>'createdBy' END;
 event:=jsonb_build_object('id',gen_random_uuid(),'by',mid,'to',target,'at',clock_timestamp(),'text',btrim(p_patch->>'text'),'acknowledged',false);
 a:=a||jsonb_build_object('activityUpdates',coalesce(a->'activityUpdates','[]')||jsonb_build_array(event));
 ELSIF p_action='ack' THEN
 IF p_patch-ARRAY['eventId']<>'{}' OR jsonb_typeof(p_patch->'eventId') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Invalid acknowledgement' USING ERRCODE='22023';END IF;
 SELECT x INTO ev FROM jsonb_array_elements(coalesce(a->'activityUpdates','[]')) x WHERE x->>'id'=p_patch->>'eventId';
 IF ev IS NULL OR ev->>'to' IS DISTINCT FROM mid OR ev->>'acknowledged'='true' THEN RAISE EXCEPTION 'ORBIT_ACK_DENIED' USING ERRCODE='42501';END IF;
 SELECT jsonb_agg(CASE WHEN x->>'id'=p_patch->>'eventId' THEN x||jsonb_build_object('acknowledged',true,'ackAt',clock_timestamp()) ELSE x END ORDER BY ord) INTO events FROM jsonb_array_elements(a->'activityUpdates') WITH ORDINALITY t(x,ord);
 a:=a||jsonb_build_object('activityUpdates',events);
 ELSE RAISE EXCEPTION 'ORBIT_ACTIVITY_COMMAND_DENIED' USING ERRCODE='42501';END IF;
 PERFORM set_config('orbit.activity_edit_activity',p_activity,true);
 PERFORM set_config('orbit.activity_edit_token',p_token::text,true);
 PERFORM orbit_tenant_internal.validate_completion_actor(w.payload->'activities'->((pos-1)::int),a,mid);
PERFORM orbit_tenant_internal.validate_completion_ack(w.payload->'activities'->((pos-1)::int),a,mid);
PERFORM orbit_tenant_internal.validate_completion_history_prefix(w.payload->'activities'->((pos-1)::int),a);
PERFORM orbit_tenant_internal.validate_activity_provenance(w.payload,jsonb_set(w.payload,ARRAY['activities',(pos-1)::text],a,false));
new_revision:=orbit_tenant_internal.persist_validated_workspace(p_subsidiary,w.revision,jsonb_set(w.payload,ARRAY['activities',(pos-1)::text],a,false));
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'activity_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision));
 PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,p_activity,auth.uid(),p_token);
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision);
END $function$
;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.recovery_candidate(p_sid uuid, p_current jsonb, p_target jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE k text; nextp jsonb:=p_current; a jsonb;b jsonb;
 mutable text[]:=ARRAY['title','type','customerId','startDate','date','time','priority','storyPoints','location','notes'];
BEGIN
 FOR k IN SELECT unnest(ARRAY['customers','activities','notes']) LOOP
  IF jsonb_typeof(p_target->k) IS DISTINCT FROM 'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x WHERE jsonb_typeof(x) IS DISTINCT FROM 'object' OR coalesce(x->>'id','')!~'^[A-Za-z0-9_-]{1,200}$') OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'Invalid recovery collection';END IF;
  nextp:=jsonb_set(nextp,ARRAY[k],p_target->k);
 END LOOP;
 PERFORM orbit_tenant_internal.validate_recovery_collections(nextp); PERFORM orbit_core.validate_recovery_activity_history(p_current,nextp); PERFORM orbit_tenant_internal.validate_recovery_document_links(p_current,nextp); PERFORM orbit_tenant_internal.validate_recovery_intray_links(p_sid,p_current,nextp);
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests r WHERE r.subsidiary_id=p_sid AND r.status='Organised' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE orbit_tenant_internal.intray_strict_link_matches(x,r.id,r.activity_id))) THEN RAISE EXCEPTION 'Restore would break In-tray links';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE coalesce(x->>'title','')='' OR coalesce(x->>'date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (coalesce(x->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') c WHERE c->>'id'=x->>'customerId')) OR (coalesce(x->>'projectId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p_current->'projects','[]')) p WHERE p->>'id'=x->>'projectId')) OR EXISTS(SELECT 1 FROM unnest(ARRAY['ownerId','coLeadId','createdBy','assignedBy']) field WHERE coalesce(x->>field,'')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_current->'members') m WHERE m->>'id'=x->>field))) THEN RAISE EXCEPTION 'Restore would introduce invalid references';END IF;
 FOR b IN SELECT value FROM jsonb_array_elements(nextp->'activities') LOOP PERFORM (b->>'date')::date;END LOOP;
 IF pg_column_size(nextp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
 RETURN nextp;
END $function$
;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.reconcile_scoped_cookies(sid uuid, payload jsonb, opening boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a jsonb; old orbit_tenant_internal.cookie_state%rowtype; aid text; own text; ttl text; st text; reasons text[]; units int; t timestamptz:=clock_timestamp(); seen_ids text[]:='{}'; 
begin
perform pg_advisory_xact_lock(hashtextextended('orbit-cookie:'||sid::text,0));
for a in select value from jsonb_array_elements(case when jsonb_typeof(payload->'activities')='array' then payload->'activities' else '[]'::jsonb end) loop
 aid:=a->>'id';own:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');ttl:=coalesce(a->>'title','Untitled');if aid is null or own is null or NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'members') x WHERE x->>'id'=own) or aid=any(seen_ids) then continue;end if;

 seen_ids:=array_append(seen_ids,aid);SELECT c.cookie_status,c.cookie_reasons,c.cookie_quarters INTO st,reasons,units FROM orbit_core.cookie_activity_condition(orbit_core_adapter.activity_deep_identity(sid,a),t,'Asia/Kuala_Lumpur') c;
 select * into old from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=aid;
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),aid,ttl,e.event,e.delta_quarters,e.reason,auth.uid()
 FROM orbit_core.cookie_reconciliation_events(old.activity_id IS NOT NULL,CASE WHEN old.member_id IS NOT NULL THEN orbit_core_adapter.people_id(sid,old.member_id) END,old.quarters,old.status,old.reasons,orbit_core_adapter.people_id(sid,own),units,st,reasons,opening,false) e ORDER BY e.event_order;
 insert into orbit_tenant_internal.cookie_state values(sid,aid,own,ttl,units,st,reasons) on conflict(subsidiary_id,activity_id) do update set member_id=excluded.member_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from orbit_tenant_internal.cookie_state where subsidiary_id=sid and not(activity_id=any(seen_ids)) loop
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),old.activity_id,old.title,e.event,e.delta_quarters,e.reason,auth.uid()
 FROM orbit_core.cookie_reconciliation_events(true,orbit_core_adapter.people_id(sid,old.member_id),old.quarters,old.status,old.reasons,NULL,NULL,NULL,NULL,false,true) e ORDER BY e.event_order;delete from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=old.activity_id;
 end loop;
end$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_capacity(p_subsidiary uuid, p_revision bigint DEFAULT NULL::bigint, p_days integer DEFAULT NULL::integer, p_points numeric DEFAULT NULL::numeric, p_recovery integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record; b orbit_tenant_internal.unified_capacity_baselines%rowtype; writing boolean:=p_revision IS NOT NULL OR p_days IS NOT NULL OR p_points IS NOT NULL OR p_recovery IS NOT NULL; sid uuid;
BEGIN
SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
sid:=CASE WHEN a.status='legacy' THEN NULL ELSE p_subsidiary END;
IF a.status<>'legacy' THEN PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary); END IF;
IF writing THEN
SELECT * INTO STRICT a FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
IF a.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
IF NOT coalesce(orbit_core.valid_capacity_baseline(p_revision,p_days,p_points,p_recovery),false) THEN RAISE EXCEPTION 'Invalid planning baseline' USING ERRCODE='22023'; END IF;
SELECT * INTO b FROM orbit_tenant_internal.update_capacity_baseline(sid,p_revision,p_days,p_points,p_recovery,auth.uid());
IF NOT FOUND THEN RAISE EXCEPTION 'Baseline changed; reload before saving' USING ERRCODE='40001'; END IF;
PERFORM orbit_tenant_internal.record_subsidiary_audit(a.email,'capacity_baseline_updated',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',b.revision,'days',b.days,'points',b.points,'recovery',b.recovery));
ELSE
SELECT * INTO b FROM orbit_tenant_internal.unified_capacity_baselines WHERE scope_key=coalesce(sid::text,'legacy') AND subsidiary_id IS NOT DISTINCT FROM sid;
IF NOT FOUND THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',30,'points',20,'recovery',0,'revision',0); END IF;
END IF;
RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',b.days,'points',b.points,'recovery',b.recovery,'revision',b.revision);
END $function$
;

-- adapters/orbit-retire-placeholder-slots.sql
-- Execute only as one atomic transaction.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_workspace_transition(p_old jsonb, p_new jsonb, p_old_revision bigint, p_new_revision bigint)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$ BEGIN PERFORM orbit_private.validate_workspace_payload(p_new); PERFORM public.orbit_validate_projects(p_new); IF p_old IS NOT NULL THEN
IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_old->'customers') c WHERE EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(c->'opportunities','[]')) o WHERE jsonb_typeof(o->'deliveryProject')='object') AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_new->'customers') n WHERE n->>'id'=c->>'id')) THEN RAISE EXCEPTION 'Customer with delivery projects cannot be deleted' USING ERRCODE='23514'; END IF; IF p_new_revision IS DISTINCT FROM p_old_revision+1 THEN RAISE EXCEPTION 'Invalid workspace revision'; END IF; IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_old->'members') m WHERE NOT (m->>'id' IN ('m3','m4','m5','m6') AND m->>'name'='Member '||substring(m->>'id' from 2)) AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_new->'members') n WHERE n->>'id'=m->>'id')) THEN RAISE EXCEPTION 'Existing member records must be preserved'; END IF; END IF; END $function$
;
DO $cleanup$ DECLARE sid uuid:='4ebdda68-9486-42c4-9db3-1668b2784820'; w record; actor record; nextp jsonb; slots text[]:=ARRAY['m3','m4','m5','m6']; n bigint; BEGIN
SELECT i.auth_user_id,i.email INTO STRICT actor FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=sid AND m.active AND m.persona='admin' AND i.auth_user_id IS NOT NULL LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor.auth_user_id,'email',actor.email,'role','authenticated')::text,true);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(sid);
IF (SELECT count(*) FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=ANY(slots) AND x->>'name'='Member '||substring(x->>'id' from 2))<>4 OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships WHERE subsidiary_id=sid AND 'm'||member_slot=ANY(slots)) OR EXISTS(SELECT 1 FROM jsonb_each(w.payload) z(k,v) CROSS JOIN unnest(slots) slot WHERE k<>'members' AND v::text ~ ('"'||slot||'([|"]|$)')) THEN RAISE EXCEPTION 'Placeholder safety check failed'; END IF;
IF EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_state WHERE subsidiary_id=sid AND member_id=ANY(slots)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_ledger WHERE subsidiary_id=sid AND member_id=ANY(slots)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=sid AND holder_slot IN (3,4,5,6)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=sid AND assigned_slot IN (3,4,5,6)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.document_uploads WHERE subsidiary_id=sid AND slot IN (3,4,5,6)) THEN RAISE EXCEPTION 'Dependent records exist'; END IF;
nextp:=jsonb_set(w.payload,'{members}',(SELECT jsonb_agg(x ORDER BY ord) FROM jsonb_array_elements(w.payload->'members') WITH ORDINALITY z(x,ord) WHERE NOT (x->>'id'=ANY(slots))));
n:=orbit_tenant_internal.persist_validated_workspace(sid,w.revision,nextp);
IF n<>w.revision+1 OR (SELECT payload FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=sid) IS DISTINCT FROM nextp THEN RAISE EXCEPTION 'Persistence mismatch'; END IF;
END $cleanup$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_workspace_transition(p_old jsonb, p_new jsonb, p_old_revision bigint, p_new_revision bigint)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$ BEGIN PERFORM orbit_private.validate_workspace_payload(p_new); PERFORM public.orbit_validate_projects(p_new); IF p_old IS NOT NULL THEN
IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_old->'customers') c WHERE EXISTS (SELECT 1 FROM jsonb_array_elements(coalesce(c->'opportunities','[]')) o WHERE jsonb_typeof(o->'deliveryProject')='object') AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_new->'customers') n WHERE n->>'id'=c->>'id')) THEN RAISE EXCEPTION 'Customer with delivery projects cannot be deleted' USING ERRCODE='23514'; END IF; IF p_new_revision IS DISTINCT FROM p_old_revision+1 THEN RAISE EXCEPTION 'Invalid workspace revision'; END IF; IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_old->'members') m WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_new->'members') n WHERE n->>'id'=m->>'id')) THEN RAISE EXCEPTION 'Existing member records must be preserved'; END IF; END IF; END $function$
;

-- adapters/orbit-canonical-activity-payload.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.canonical_activity_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb; m jsonb; activities jsonb:='[]'; members jsonb:='[]'; pid uuid;
BEGIN
FOR m IN SELECT value FROM jsonb_array_elements(p_payload->'members') LOOP
pid:=orbit_core_adapter.people_id(p_sid,m->>'id'); members:=members||jsonb_build_array(m||jsonb_build_object('id',pid)); END LOOP;
FOR a IN SELECT value FROM jsonb_array_elements(p_payload->'activities') LOOP activities:=activities||jsonb_build_array(orbit_core_adapter.activity_deep_identity(p_sid,a)); END LOOP;
RETURN p_payload||jsonb_build_object('members',members,'activities',activities);
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.canonical_activity_payload(uuid,jsonb) FROM PUBLIC,anon,authenticated;

-- adapters/orbit-checklist-identity.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.map_event(p_sid uuid,p_event jsonb,p_fields text[]) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.people_id(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.people_id(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
IF jsonb_typeof(a->'checklist')='array' THEN a:=jsonb_set(a,ARRAY['checklist'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,ARRAY['by']) ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements(a->'checklist') WITH ORDINALITY z(e,ord))); END IF;
RETURN a;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_deep_identity(p_sid uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb:=orbit_core_adapter.activity_identity(p_sid,p_activity); k text; fields text[]; mapped jsonb;
BEGIN
IF jsonb_typeof(a->'completion')='object' THEN a:=jsonb_set(a,ARRAY['completion'],orbit_core_adapter.map_event(p_sid,a->'completion',ARRAY['by','to'])); END IF;
FOREACH k IN ARRAY ARRAY['nudges','completionHistory','planHistory','reopenHistory','checklist','checklistHistory','activityUpdates'] LOOP
IF jsonb_typeof(a->k)='array' THEN
fields:=CASE k WHEN 'nudges' THEN ARRAY['from','to'] WHEN 'planHistory' THEN ARRAY['by','person','planner'] ELSE ARRAY['by','to'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO mapped FROM jsonb_array_elements(a->k) WITH ORDINALITY z(e,ord);
a:=jsonb_set(a,ARRAY[k],mapped);
END IF;
END LOOP;
IF jsonb_typeof(a->'planDate')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,key)::text,value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planDate'); a:=jsonb_set(a,ARRAY['planDate'],mapped); END IF;
IF jsonb_typeof(a->'planOrder')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|')),value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planOrder'); a:=jsonb_set(a,ARRAY['planOrder'],mapped); END IF;
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.map_legacy_event(p_sid uuid,p_event jsonb,p_fields text[]) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.member_slot(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.member_slot(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
IF jsonb_typeof(a->'checklist')='array' THEN a:=jsonb_set(a,ARRAY['checklist'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,ARRAY['by']) ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements(a->'checklist') WITH ORDINALITY z(e,ord))); END IF;
RETURN a;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_deep_legacy_identity(p_sid uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb:=orbit_core_adapter.activity_legacy_identity(p_sid,p_activity); k text; fields text[]; mapped jsonb;
BEGIN
IF jsonb_typeof(a->'completion')='object' THEN a:=jsonb_set(a,ARRAY['completion'],orbit_core_adapter.map_legacy_event(p_sid,a->'completion',ARRAY['by','to'])); END IF;
FOREACH k IN ARRAY ARRAY['nudges','completionHistory','planHistory','reopenHistory','checklist','checklistHistory','activityUpdates'] LOOP
IF jsonb_typeof(a->k)='array' THEN
fields:=CASE k WHEN 'nudges' THEN ARRAY['from','to'] WHEN 'planHistory' THEN ARRAY['by','person','planner'] ELSE ARRAY['by','to'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO mapped FROM jsonb_array_elements(a->k) WITH ORDINALITY z(e,ord);
a:=jsonb_set(a,ARRAY[k],mapped);
END IF;
END LOOP;
IF jsonb_typeof(a->'planDate')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.member_slot(p_sid,key)::text,value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planDate'); a:=jsonb_set(a,ARRAY['planDate'],mapped); END IF;
IF jsonb_typeof(a->'planOrder')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.member_slot(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|')),value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planOrder'); a:=jsonb_set(a,ARRAY['planOrder'],mapped); END IF;
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

-- adapters/orbit-canonical-workspace-payload.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.canonical_workspace_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE p jsonb; c jsonb; customers jsonb:='[]'; collection text; records jsonb; fields text[];
BEGIN
p:=orbit_core_adapter.canonical_activity_payload(p_sid,p_payload);
IF coalesce(p->>'activeUserId','')<>'' THEN p:=jsonb_set(p,'{activeUserId}',to_jsonb(orbit_core_adapter.people_id(p_sid,p->>'activeUserId'))); END IF;
FOR c IN SELECT value FROM jsonb_array_elements(p->'customers') LOOP
IF coalesce(c->>'relationshipOwner','')<>'' THEN c:=jsonb_set(c,'{relationshipOwner}',to_jsonb(orbit_core_adapter.people_id(p_sid,c->>'relationshipOwner'))); END IF;
customers:=customers||jsonb_build_array(c); END LOOP;
p:=jsonb_set(p,'{customers}',customers);
FOREACH collection IN ARRAY ARRAY['meetingAgenda','projects'] LOOP
IF jsonb_typeof(p->collection)='array' THEN
fields:=CASE collection WHEN 'meetingAgenda' THEN ARRAY['assignee','createdBy','updatedBy','archivedBy'] ELSE ARRAY['lead','createdBy','updatedBy','archivedBy'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->collection) WITH ORDINALITY z(e,ord);
p:=jsonb_set(p,ARRAY[collection],records);
END IF;
END LOOP;
RETURN p;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.canonical_workspace_payload(uuid,jsonb) FROM PUBLIC,anon,authenticated;

-- adapters/orbit-legacy-workspace-payload.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.legacy_workspace_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE p jsonb:=p_payload; a jsonb; m jsonb; c jsonb; activities jsonb:='[]'; members jsonb:='[]'; customers jsonb:='[]'; collection text; records jsonb; fields text[];
BEGIN
FOR m IN SELECT value FROM jsonb_array_elements(p->'members') LOOP members:=members||jsonb_build_array(m||jsonb_build_object('id',orbit_core_adapter.member_slot(p_sid,m->>'id'))); END LOOP;
FOR a IN SELECT value FROM jsonb_array_elements(p->'activities') LOOP activities:=activities||jsonb_build_array(orbit_core_adapter.activity_deep_legacy_identity(p_sid,a)); END LOOP;
FOR c IN SELECT value FROM jsonb_array_elements(p->'customers') LOOP IF coalesce(c->>'relationshipOwner','')<>'' THEN c:=jsonb_set(c,'{relationshipOwner}',to_jsonb(orbit_core_adapter.member_slot(p_sid,c->>'relationshipOwner'))); END IF; customers:=customers||jsonb_build_array(c); END LOOP;
IF coalesce(p->>'activeUserId','')<>'' THEN p:=jsonb_set(p,'{activeUserId}',to_jsonb(orbit_core_adapter.member_slot(p_sid,p->>'activeUserId'))); END IF;
p:=p||jsonb_build_object('members',members,'activities',activities,'customers',customers);
FOREACH collection IN ARRAY ARRAY['meetingAgenda','projects'] LOOP
IF jsonb_typeof(p->collection)='array' THEN
fields:=CASE collection WHEN 'meetingAgenda' THEN ARRAY['assignee','createdBy','updatedBy','archivedBy'] ELSE ARRAY['lead','createdBy','updatedBy','archivedBy'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->collection) WITH ORDINALITY z(e,ord);
p:=jsonb_set(p,ARRAY[collection],records);
END IF;
END LOOP;
RETURN p;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.legacy_workspace_payload(uuid,jsonb) FROM PUBLIC,anon,authenticated;

-- adapters/orbit-canonical-workspace-boundary.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.read_canonical_workspace(p_sid uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE r record; BEGIN
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_sid) THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
SELECT revision INTO STRICT r FROM orbit_tenant_internal.current_record_sets WHERE subsidiary_id=p_sid;
RETURN jsonb_build_object('subsidiary_id',p_sid,'revision',r.revision,'payload',orbit_core_adapter.canonical_workspace_payload(p_sid,orbit_tenant_internal.assemble_operational_payload_raw(p_sid)));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.read_canonical_workspace(uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_core_adapter.persist_canonical_workspace(p_sid uuid,p_revision bigint,p_payload jsonb) RETURNS bigint LANGUAGE plpgsql SET search_path='' SET lock_timeout='5s' AS $f$
DECLARE w record; legacy jsonb; nextrev bigint; BEGIN
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_sid AND a.persona<>'observer') THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
legacy:=orbit_core_adapter.legacy_workspace_payload(p_sid,p_payload);
IF orbit_core_adapter.canonical_workspace_payload(p_sid,legacy) IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'ORBIT_CANONICAL_PAYLOAD_MISMATCH' USING ERRCODE='22023'; END IF;
nextrev:=orbit_tenant_internal.persist_validated_workspace(p_sid,p_revision,legacy);
IF orbit_core_adapter.canonical_workspace_payload(p_sid,orbit_tenant_internal.assemble_operational_payload_raw(p_sid)) IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'ORBIT_CANONICAL_PERSISTENCE_MISMATCH' USING ERRCODE='40001'; END IF;
RETURN nextrev;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.persist_canonical_workspace(uuid,bigint,jsonb) FROM PUBLIC,anon,authenticated;
-- adapters/orbit-people-actor.sql
CREATE OR REPLACE FUNCTION orbit_tenant_internal.universal_people_actor(sid uuid)
RETURNS TABLE(persona text,people_id uuid,email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $f$
BEGIN
RETURN QUERY SELECT m.persona,i.people_id,i.email FROM orbit_tenant_internal.subsidiaries s JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id JOIN orbit_tenant_internal.identities i ON i.email=m.email
WHERE s.id=sid AND (s.status='active' OR (s.status='legacy' AND s.name='NexPipo')) AND m.active AND m.persona<>'observer' AND i.people_id IS NOT NULL AND auth.uid() IS NOT NULL AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email') FOR SHARE OF s,m,i;
IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.universal_people_actor(uuid) FROM PUBLIC,anon,authenticated;

-- adapters/orbit-people-authority.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.actor_context(p_subsidiary uuid,p_permission text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $f$
DECLARE a record; pid uuid;
BEGIN
SELECT * INTO STRICT a FROM orbit_tenant_internal.universal_people_actor(p_subsidiary);
pid:=a.people_id;
IF p_permission IS NOT NULL THEN
IF p_permission NOT IN ('foreward','executive_nudge','nudge_override','intray_submission','attention') THEN RAISE EXCEPTION 'Invalid authority' USING ERRCODE='22023'; END IF;
IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,p_permission) THEN RAISE EXCEPTION 'Assigned authority required' USING ERRCODE='42501'; END IF;
END IF;
RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'people_id',pid,'persona',a.persona);
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.nudge_actor_context(p_subsidiary uuid,p_mode text) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $f$
DECLARE a jsonb;
BEGIN
IF p_mode IS NULL OR p_mode NOT IN ('standard','custom','nudge_override') THEN RAISE EXCEPTION 'Invalid Nudge mode' USING ERRCODE='22023'; END IF;
a:=orbit_core_adapter.actor_context(p_subsidiary,'executive_nudge');
PERFORM orbit_tenant_internal.require_nudge_authority(p_subsidiary,p_mode);
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

-- adapters/orbit-canonical-plan-trail.sql
CREATE OR REPLACE FUNCTION orbit_core_adapter.plan_activity(p_sid uuid,p_revision bigint,p_activity text,p_day date) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE a jsonb; w record; original jsonb; converted jsonb; changed jsonb; idx bigint; today date;
BEGIN
a:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord-1 INTO STRICT original,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
converted:=orbit_core_adapter.activity_deep_identity(p_sid,original);
today:=(statement_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
changed:=orbit_core.leading_trail_transition(converted,a->>'persona',(a->>'people_id')::uuid,(a->>'people_id')::uuid,'planned',p_day,today,today,'');

RETURN orbit_core_adapter.persist_canonical_workspace(p_sid,p_revision,jsonb_set(orbit_core_adapter.canonical_workspace_payload(p_sid,w.payload),ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.plan_activity(uuid,bigint,text,date) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.transition_activity(p_sid uuid,p_revision bigint,p_activity text,p_day date,p_action text,p_view date,p_reason text) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE a jsonb; w record; original jsonb; converted jsonb; changed jsonb; idx bigint; today date;
BEGIN
a:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord-1 INTO STRICT original,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
converted:=orbit_core_adapter.activity_deep_identity(p_sid,original);
today:=(statement_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
changed:=orbit_core.leading_trail_transition(converted,a->>'persona',(a->>'people_id')::uuid,(a->>'people_id')::uuid,p_action,p_day,p_view,today,p_reason);

RETURN orbit_core_adapter.persist_canonical_workspace(p_sid,p_revision,jsonb_set(orbit_core_adapter.canonical_workspace_payload(p_sid,w.payload),ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.transition_activity(uuid,bigint,text,date,text,date,text) FROM PUBLIC,anon,authenticated;
