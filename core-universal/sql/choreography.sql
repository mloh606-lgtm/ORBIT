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
