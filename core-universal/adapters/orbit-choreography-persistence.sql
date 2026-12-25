CREATE OR REPLACE FUNCTION orbit_core_adapter.move_ranked_activity(p_sid uuid,p_revision bigint,p_person uuid,p_day date,p_activity text,p_ids text[]) RETURNS bigint LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '5s' AS $f$
DECLARE actor jsonb; w record; a jsonb; idx bigint; movement jsonb; activities jsonb; result jsonb; k text; n bigint; slot text;
BEGIN
actor:=orbit_core_adapter.actor_context(p_sid);
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_sid);
IF w.revision IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT jsonb_agg(orbit_core_adapter.activity_deep_identity(p_sid,e) ORDER BY ord) INTO activities FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(e,ord);
movement:=orbit_core.validate_ranked_choreography_move(activities,actor->>'persona',(actor->>'people_id')::uuid,p_person,p_day,p_activity,p_ids);
IF movement->>'fromRank'=movement->>'rank' THEN RETURN w.revision; END IF;
k:=p_person::text||'|'||p_day::text; result:=w.payload;
FOR a,idx IN SELECT e,ord FROM jsonb_array_elements(activities) WITH ORDINALITY z(e,ord) WHERE e->>'id'=ANY(p_ids) LOOP
a:=a||jsonb_build_object('planOrder',coalesce(a->'planOrder','{}')||jsonb_build_object(k,array_position(p_ids,a->>'id')-1));
IF a->>'id'=p_activity THEN a:=a||jsonb_build_object('planHistory',coalesce(a->'planHistory','[]')||jsonb_build_array(movement||jsonb_build_object('id',gen_random_uuid(),'action','reordered','person',p_person,'date',p_day,'by',actor->>'people_id','at',clock_timestamp()))); END IF;
result:=jsonb_set(result,ARRAY['activities',(idx-1)::text],orbit_core_adapter.activity_deep_legacy_identity(p_sid,a),false);
END LOOP;
n:=orbit_tenant_internal.persist_validated_workspace(p_sid,w.revision,result);
slot:=orbit_core_adapter.member_slot(p_sid,p_person::text);
PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'activity_queue_reordered',jsonb_build_object('subsidiary_id',p_sid,'person',slot,'activity_id',p_activity,'date',p_day,'revision',n));
RETURN n;
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.move_ranked_activity(uuid,bigint,uuid,date,text,text[]) FROM PUBLIC,anon,authenticated;
