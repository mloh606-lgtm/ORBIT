CREATE OR REPLACE FUNCTION orbit_core_adapter.plan_activity(p_sid uuid,p_revision bigint,p_activity text,p_day date) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE a jsonb; w record; original jsonb; converted jsonb; changed jsonb; idx bigint; today date;
BEGIN
a:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord-1 INTO STRICT original,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
converted:=orbit_core_adapter.activity_deep_identity(p_sid,original);
today:=(statement_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
changed:=orbit_core.leading_trail_transition(converted,a->>'persona',(a->>'people_id')::uuid,(a->>'people_id')::uuid,'planned',p_day,today,today,'');

RETURN orbit_core_adapter.persist_canonical_workspace(p_sid,p_revision,jsonb_set(orbit_core_adapter.canonical_workspace_payload(p_sid,w.payload),ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.plan_activity(uuid,bigint,text,date) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_core_adapter.transition_activity(p_sid uuid,p_revision bigint,p_activity text,p_day date,p_action text,p_view date,p_reason text) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE a jsonb; w record; original jsonb; converted jsonb; changed jsonb; idx bigint; today date;
BEGIN
a:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT e,ord-1 INTO STRICT original,idx FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord) WHERE e->>'id'=p_activity;
converted:=orbit_core_adapter.activity_deep_identity(p_sid,original);
today:=(statement_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
changed:=orbit_core.leading_trail_transition(converted,a->>'persona',(a->>'people_id')::uuid,(a->>'people_id')::uuid,p_action,p_day,p_view,today,p_reason);

RETURN orbit_core_adapter.persist_canonical_workspace(p_sid,p_revision,jsonb_set(orbit_core_adapter.canonical_workspace_payload(p_sid,w.payload),ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.transition_activity(uuid,bigint,text,date,text,date,text) FROM PUBLIC,anon,authenticated;
