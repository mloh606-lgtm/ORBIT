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