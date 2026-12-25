CREATE OR REPLACE FUNCTION orbit_core_adapter.canonical_activity_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb; m jsonb; activities jsonb:='[]'; members jsonb:='[]'; pid uuid;
BEGIN
FOR m IN SELECT value FROM jsonb_array_elements(p_payload->'members') LOOP
pid:=orbit_core_adapter.people_id(p_sid,m->>'id'); members:=members||jsonb_build_array(m||jsonb_build_object('id',pid)); END LOOP;
FOR a IN SELECT value FROM jsonb_array_elements(p_payload->'activities') LOOP activities:=activities||jsonb_build_array(orbit_core_adapter.activity_deep_identity(p_sid,a)); END LOOP;
RETURN p_payload||jsonb_build_object('members',members,'activities',activities);
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.canonical_activity_payload(uuid,jsonb) FROM PUBLIC,anon,authenticated;
