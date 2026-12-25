CREATE OR REPLACE FUNCTION orbit_core_adapter.canonical_workspace_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE p jsonb; c jsonb; customers jsonb:='[]';
BEGIN
p:=orbit_core_adapter.canonical_activity_payload(p_sid,p_payload);
IF coalesce(p->>'activeUserId','')<>'' THEN p:=jsonb_set(p,'{activeUserId}',to_jsonb(orbit_core_adapter.people_id(p_sid,p->>'activeUserId'))); END IF;
FOR c IN SELECT value FROM jsonb_array_elements(p->'customers') LOOP
IF coalesce(c->>'relationshipOwner','')<>'' THEN c:=jsonb_set(c,'{relationshipOwner}',to_jsonb(orbit_core_adapter.people_id(p_sid,c->>'relationshipOwner'))); END IF;
customers:=customers||jsonb_build_array(c); END LOOP;
RETURN jsonb_set(p,'{customers}',customers);
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.canonical_workspace_payload(uuid,jsonb) FROM PUBLIC,anon,authenticated;
