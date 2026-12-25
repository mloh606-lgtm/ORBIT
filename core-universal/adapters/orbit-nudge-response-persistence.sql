CREATE OR REPLACE FUNCTION orbit_core_adapter.respond_nudge(p_sid uuid,p_revision bigint,p_activity text,p_event text,p_choice text) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE actor jsonb; w record; a jsonb; b jsonb; idx bigint; n bigint; stamp timestamptz:=clock_timestamp();
BEGIN
actor:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord INTO STRICT a,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
b:=orbit_core_adapter.activity_deep_identity(p_sid,a);
IF p_choice='ack' THEN b:=orbit_core.simple_nudge_acknowledgement(b,(actor->>'people_id')::uuid,p_event,stamp);
ELSE b:=orbit_core.activity_nudge_response(b,(actor->>'people_id')::uuid,p_event,p_choice,stamp,'Asia/Kuala_Lumpur'); END IF;
b:=orbit_core_adapter.activity_deep_legacy_identity(p_sid,b);
IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_sid AND status='legacy') THEN INSERT INTO orbit_tenant_internal.nudge_response_permits VALUES(txid_current(),auth.uid(),p_activity,a,b); END IF;
n:=orbit_tenant_internal.persist_validated_workspace(p_sid,w.revision,jsonb_set(w.payload,ARRAY['activities',(idx-1)::text],b,false));
DELETE FROM orbit_tenant_internal.nudge_response_permits p WHERE p.tx=txid_current() AND p.actor=auth.uid() AND p.activity=p_activity;
PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'activity_nudge_respond',jsonb_build_object('subsidiary_id',p_sid,'activity_id',p_activity,'nudge_id',p_event,'revision',n));
RETURN n;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.respond_nudge(uuid,bigint,text,text,text) FROM PUBLIC,anon,authenticated;
