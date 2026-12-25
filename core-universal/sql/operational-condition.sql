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
