CREATE OR REPLACE FUNCTION orbit_core_adapter.read_canonical_workspace(p_sid uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE r record; BEGIN
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_sid) THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
SELECT revision INTO STRICT r FROM orbit_tenant_internal.current_record_sets WHERE subsidiary_id=p_sid;
RETURN jsonb_build_object('subsidiary_id',p_sid,'revision',r.revision,'payload',orbit_core_adapter.canonical_workspace_payload(p_sid,orbit_tenant_internal.assemble_operational_payload_raw(p_sid)));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.read_canonical_workspace(uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_core_adapter.persist_canonical_workspace(p_sid uuid,p_revision bigint,p_payload jsonb) RETURNS bigint LANGUAGE plpgsql SET search_path='' SET lock_timeout='5s' AS $f$
DECLARE w record; legacy jsonb; nextrev bigint; BEGIN
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_sid AND a.persona<>'observer') THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
legacy:=orbit_core_adapter.legacy_workspace_payload(p_sid,p_payload);
IF orbit_core_adapter.canonical_workspace_payload(p_sid,legacy) IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'ORBIT_CANONICAL_PAYLOAD_MISMATCH' USING ERRCODE='22023'; END IF;
nextrev:=orbit_tenant_internal.persist_validated_workspace(p_sid,p_revision,legacy);
IF orbit_core_adapter.canonical_workspace_payload(p_sid,orbit_tenant_internal.assemble_operational_payload_raw(p_sid)) IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'ORBIT_CANONICAL_PERSISTENCE_MISMATCH' USING ERRCODE='40001'; END IF;
RETURN nextrev;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.persist_canonical_workspace(uuid,bigint,jsonb) FROM PUBLIC,anon,authenticated;