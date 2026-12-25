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
