CREATE OR REPLACE FUNCTION orbit_core_adapter.actor_context(p_subsidiary uuid,p_permission text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $f$
DECLARE a record; pid uuid;
BEGIN
SELECT * INTO STRICT a FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
pid:=orbit_core_adapter.people_id(p_subsidiary,'m'||a.member_slot);
IF p_permission IS NOT NULL THEN
IF p_permission NOT IN ('foreward','executive_nudge','nudge_override','intray_submission','attention') THEN RAISE EXCEPTION 'Invalid authority' USING ERRCODE='22023'; END IF;
IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,p_permission) THEN RAISE EXCEPTION 'Assigned authority required' USING ERRCODE='42501'; END IF;
END IF;
RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'people_id',pid,'persona',a.persona);
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.nudge_actor_context(p_subsidiary uuid,p_mode text) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path TO '' AS $f$
DECLARE a jsonb;
BEGIN
IF p_mode IS NULL OR p_mode NOT IN ('standard','custom','nudge_override') THEN RAISE EXCEPTION 'Invalid Nudge mode' USING ERRCODE='22023'; END IF;
a:=orbit_core_adapter.actor_context(p_subsidiary,'executive_nudge');
PERFORM orbit_tenant_internal.require_nudge_authority(p_subsidiary,p_mode);
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;
