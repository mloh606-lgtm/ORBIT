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
