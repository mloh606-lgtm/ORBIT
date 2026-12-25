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
