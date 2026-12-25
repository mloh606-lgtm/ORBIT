CREATE OR REPLACE FUNCTION orbit_core_adapter.send_executive_nudge(p_subsidiary uuid, p_revision bigint, p_activity text, p_kind text, p_message text, p_mode text, p_source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY INVOKER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; idx bigint; built jsonb; e jsonb; recipient text; n bigint; legacy boolean;
BEGIN
SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
PERFORM orbit_core_adapter.nudge_actor_context(p_subsidiary,p_mode);
SELECT status='legacy' INTO STRICT legacy FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary;
IF legacy AND actor.persona<>'admin' THEN RAISE EXCEPTION 'Existing NexPipo administrator restriction' USING ERRCODE='42501'; END IF;
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT x,ord INTO STRICT a,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_activity;
built:=orbit_core.build_executive_nudge(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),orbit_core_adapter.people_id(p_subsidiary,'m'||actor.member_slot),p_kind,p_message,p_mode,p_source,clock_timestamp());
e:=orbit_core_adapter.map_legacy_event(p_subsidiary,built->'event',ARRAY['from','to']); recipient:=e->>'to';
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=recipient FOR SHARE OF m,i) THEN RAISE EXCEPTION 'No active accountable recipient' USING ERRCODE='42501'; END IF;
IF legacy THEN INSERT INTO orbit_private.nudge_write_permit VALUES(txid_current(),auth.uid(),p_activity,e); END IF;
n:=orbit_tenant_internal.persist_validated_workspace(p_subsidiary,w.revision,jsonb_set(w.payload,ARRAY['activities',(idx-1)::text,'nudges'],coalesce(a->'nudges','[]')||jsonb_build_array(e),true));
IF legacy THEN DELETE FROM orbit_private.nudge_write_permit p WHERE p.tx=txid_current() AND p.actor=auth.uid(); END IF;
PERFORM orbit_tenant_internal.record_subsidiary_audit(actor.email,'executive_nudge_send',jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'nudge_id',e->>'id','revision',n,'mode',p_mode));
RETURN jsonb_build_object('id',e->>'id','revision',n,'subsidiary_id',p_subsidiary,'pending',built->'pending','recent',built->'recent');
END $function$
;
REVOKE ALL ON FUNCTION orbit_core_adapter.send_executive_nudge(uuid,bigint,text,text,text,text,text) FROM PUBLIC,anon,authenticated;
