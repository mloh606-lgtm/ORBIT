-- Standalone choreography eligibility. Trusted adapter supplies persona and canonical People IDs.
-- Activity ownerId, coLeadId, createdBy and assignedBy must be canonical UUID strings.
CREATE OR REPLACE FUNCTION orbit_core.can_choreograph_activity(p_persona text,p_actor uuid,p_person uuid,p_activity jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $function$
SELECT coalesce(p_persona IN ('admin','lead','pm','member') AND p_actor IS NOT NULL AND p_person IS NOT NULL AND (p_activity->>'ownerId'=p_person::text OR p_activity->>'coLeadId'=p_person::text OR (coalesce(p_activity->>'ownerId','')='' AND p_activity->>'createdBy'=p_person::text)) AND coalesce(p_activity->>'status','') !~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND coalesce(p_activity->>'stage','') !~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND (p_persona='admin' OR p_actor=p_person OR p_activity->>'createdBy'=p_actor::text OR p_activity->>'assignedBy'=p_actor::text),false)
$function$;
REVOKE ALL ON FUNCTION orbit_core.can_choreograph_activity(text,uuid,uuid,jsonb) FROM PUBLIC;
