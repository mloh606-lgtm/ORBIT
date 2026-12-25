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
