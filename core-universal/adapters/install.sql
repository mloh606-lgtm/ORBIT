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

CREATE OR REPLACE FUNCTION orbit_core_adapter.map_event(p_sid uuid,p_event jsonb,p_fields text[]) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.people_id(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.people_id(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
RETURN a;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.activity_deep_identity(p_sid uuid,p_activity jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE a jsonb:=orbit_core_adapter.activity_identity(p_sid,p_activity); k text; fields text[]; mapped jsonb;
BEGIN
IF jsonb_typeof(a->'completion')='object' THEN a:=jsonb_set(a,ARRAY['completion'],orbit_core_adapter.map_event(p_sid,a->'completion',ARRAY['by','to'])); END IF;
FOREACH k IN ARRAY ARRAY['nudges','completionHistory','planHistory','reopenHistory'] LOOP
IF jsonb_typeof(a->k)='array' THEN
fields:=CASE k WHEN 'nudges' THEN ARRAY['from','to'] WHEN 'planHistory' THEN ARRAY['by','person','planner'] ELSE ARRAY['by','to'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO mapped FROM jsonb_array_elements(a->k) WITH ORDINALITY z(e,ord);
a:=jsonb_set(a,ARRAY[k],mapped);
END IF;
END LOOP;
IF jsonb_typeof(a->'planDate')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,key)::text,value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planDate'); a:=jsonb_set(a,ARRAY['planDate'],mapped); END IF;
IF jsonb_typeof(a->'planOrder')='object' THEN SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|')),value),'{}'::jsonb) INTO mapped FROM jsonb_each(a->'planOrder'); a:=jsonb_set(a,ARRAY['planOrder'],mapped); END IF;
RETURN a;
END $f$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA orbit_core_adapter FROM PUBLIC,anon,authenticated;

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
changed:=orbit_core_adapter.activity_deep_legacy_identity(p_sid,changed);
RETURN orbit_tenant_internal.persist_validated_workspace(p_sid,p_revision,jsonb_set(w.payload,ARRAY['activities',idx::text],changed));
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
changed:=orbit_core_adapter.activity_deep_legacy_identity(p_sid,changed);
RETURN orbit_tenant_internal.persist_validated_workspace(p_sid,p_revision,jsonb_set(w.payload,ARRAY['activities',idx::text],changed));
END $f$;
REVOKE ALL ON FUNCTION orbit_core_adapter.transition_activity(uuid,bigint,text,date,text,date,text) FROM PUBLIC,anon,authenticated;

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

CREATE TABLE IF NOT EXISTS orbit_tenant_internal.historical_completion_evidence(subsidiary_id uuid NOT NULL,activity_id text NOT NULL,creator_people_id uuid NOT NULL,source_revision bigint NOT NULL,source_kind text NOT NULL,evidence jsonb NOT NULL,PRIMARY KEY(subsidiary_id,activity_id));
ALTER TABLE orbit_tenant_internal.historical_completion_evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.historical_completion_evidence FROM PUBLIC,anon,authenticated;
INSERT INTO orbit_tenant_internal.historical_completion_evidence
SELECT r.subsidiary_id,r.record_id,i.people_id,h.revision,h.source_kind,jsonb_build_object('id',x->>'id','status',x->'status','stage',x->'stage','createdBy',x->'createdBy')
FROM orbit_tenant_internal.operational_records r JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=r.subsidiary_id AND 'm'||m.member_slot=r.body->>'createdBy' JOIN orbit_tenant_internal.identities i USING(email)
JOIN orbit_tenant_internal.unified_recovery_history h ON h.source_kind='legacy' AND h.workspace_key='main' AND h.subsidiary_id IS NULL AND h.revision=332 AND h.protected
CROSS JOIN LATERAL jsonb_array_elements(h.payload->'activities') x
WHERE r.collection='activities' AND orbit_tenant_internal.has_historical_completion(r.subsidiary_id,r.body) AND x->>'id'=r.record_id AND x->'createdBy' IS NOT DISTINCT FROM r.body->'createdBy' AND (x->>'status'='Done' OR x->>'stage'='Done') AND coalesce(x->'completion'->>'id','')='' ON CONFLICT (subsidiary_id,activity_id) DO NOTHING;
DO $t$ BEGIN IF (SELECT count(*) FROM orbit_tenant_internal.historical_completion_evidence)<>42 THEN RAISE EXCEPTION 'Evidence count mismatch'; END IF; END $t$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.has_historical_completion(p_subsidiary uuid,p_activity jsonb) RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $f$
SELECT coalesce(p_activity->'completion'->>'id','')='' AND (coalesce(p_activity->>'status'='Done',false) OR coalesce(p_activity->>'stage'='Done',false)) AND EXISTS(SELECT 1 FROM orbit_tenant_internal.historical_completion_evidence e JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=e.subsidiary_id AND 'm'||m.member_slot=p_activity->>'createdBy' JOIN orbit_tenant_internal.identities i ON i.email=m.email AND i.people_id=e.creator_people_id WHERE e.subsidiary_id=p_subsidiary AND e.activity_id=p_activity->>'id')
$f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.has_historical_completion(uuid,jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_activity_internal.memory_actor_guard_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $f$
DECLARE pid uuid;
BEGIN
IF new.kind NOT IN ('Activity created','Checklist updated','Completion submitted','Progress update') THEN RETURN new; END IF;
IF new.actor_slot IS NULL OR new.actor_slot !~ '^m[0-9]+$' THEN RETURN new; END IF;
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
WHERE m.subsidiary_id=new.subsidiary_id AND 'm'||m.member_slot=new.actor_slot AND (m.created_at<=new.created_at OR (m.created_at IS NULL AND m.active AND m.persona<>'observer' AND i.auth_user_id=auth.uid() AND lower(i.email)=lower(auth.jwt()->>'email') AND new.actor_people_id=i.people_id AND new.created_at>=transaction_timestamp() AND new.created_at<=clock_timestamp()));
IF pid IS NULL OR (new.actor_people_id IS NOT NULL AND new.actor_people_id<>pid) THEN RAISE EXCEPTION 'Operational event People identity mismatch' USING ERRCODE='42501'; END IF;
new.actor_people_id:=pid; RETURN new;
END $f$;
REVOKE ALL ON FUNCTION orbit_activity_internal.memory_actor_guard_v1() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.lifecycle(p_subsidiary uuid, p_expected_revision bigint, p_activity text, p_token uuid, p_action text, p_patch jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; pos bigint; mid text; elevated boolean; creator boolean; owner boolean; closed boolean; event jsonb; new_owner text; new_revision bigint; stage text; events jsonb; ev jsonb; target text;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
 SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_expected_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 IF p_patch IS NULL OR jsonb_typeof(p_patch)<>'object' OR p_action IS NULL THEN RAISE EXCEPTION 'Invalid activity command' USING ERRCODE='22023';END IF;
 SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=p_activity;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read l WHERE l.subsidiary_id=p_subsidiary AND l.activity_id=p_activity AND l.holder_uid=auth.uid() AND l.holder_slot=actor.member_slot AND l.tab_token=p_token AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_REQUIRED' USING ERRCODE='42501';END IF;
 elevated:=actor.persona IN ('admin','lead','pm');creator:=mid IS NOT DISTINCT FROM a->>'createdBy';owner:=mid IS NOT DISTINCT FROM coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
 closed:=coalesce(a->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(a->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$';
 IF p_action='edit' AND (creator OR elevated) AND NOT closed THEN
 IF p_patch='{}' OR p_patch-ARRAY['title','notes','priority','date','time','type','location','projectId']<>'{}' THEN RAISE EXCEPTION 'Invalid edit fields' USING ERRCODE='22023';END IF;
 IF p_patch?'title' THEN IF jsonb_typeof(p_patch->'title')<>'string' OR length(btrim(p_patch->>'title')) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'Invalid title' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('title',btrim(p_patch->>'title'));END IF;
 IF p_patch?'notes' THEN IF jsonb_typeof(p_patch->'notes')<>'string' OR length(p_patch->>'notes')>4000 THEN RAISE EXCEPTION 'Invalid notes' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('notes',p_patch->>'notes');END IF;
 IF p_patch?'priority' THEN IF jsonb_typeof(p_patch->'priority')<>'string' OR p_patch->>'priority' NOT IN ('Low','Normal','High','Critical') THEN RAISE EXCEPTION 'Invalid priority' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('priority',p_patch->>'priority');END IF;
 IF p_patch?'date' THEN IF jsonb_typeof(p_patch->'date')<>'string' OR p_patch->>'date'!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN RAISE EXCEPTION 'Invalid date' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('date',(p_patch->>'date')::date);END IF;
 IF p_patch?'time' THEN IF jsonb_typeof(p_patch->'time') IS DISTINCT FROM 'string' OR (p_patch->>'time'<>'' AND p_patch->>'time'!~'^([01][0-9]|2[0-3]):[0-5][0-9]$') THEN RAISE EXCEPTION 'Invalid time' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('time',p_patch->>'time');END IF;
 IF p_patch?'type' THEN IF jsonb_typeof(p_patch->'type') IS DISTINCT FROM 'string' OR p_patch->>'type' NOT IN ('To-do','Meeting','Call','Follow-up','Deadline') THEN RAISE EXCEPTION 'Invalid type' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('type',p_patch->>'type');END IF;
 IF p_patch?'location' THEN IF jsonb_typeof(p_patch->'location') IS DISTINCT FROM 'string' OR length(p_patch->>'location')>500 THEN RAISE EXCEPTION 'Invalid location' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('location',p_patch->>'location');END IF;
 IF p_patch?'projectId' THEN
 IF jsonb_typeof(p_patch->'projectId') IS DISTINCT FROM 'string' OR (p_patch->>'projectId'<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(w.payload->'projects','[]')) p WHERE p->>'id'=p_patch->>'projectId' AND p->>'status'<>'Archived')) THEN RAISE EXCEPTION 'ORBIT_PROJECT_LINK_DENIED' USING ERRCODE='42501';END IF;
 a:=a||jsonb_build_object('projectId',p_patch->>'projectId');END IF;
 ELSIF p_action='assign' AND elevated AND NOT closed THEN
 IF p_patch-ARRAY['ownerId']<>'{}' OR jsonb_typeof(p_patch->'ownerId') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
 new_owner:=p_patch->>'ownerId';
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=new_owner FOR SHARE OF m,i) OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=new_owner) THEN RAISE EXCEPTION 'ORBIT_ASSIGNMENT_DENIED' USING ERRCODE='42501';END IF;
 a:=a||jsonb_build_object('ownerId',new_owner,'assignedBy',mid);
 ELSIF p_action='progress' AND (owner OR mid IS NOT DISTINCT FROM a->>'coLeadId' OR elevated) AND NOT closed THEN
 stage:=p_patch->>'stage';IF p_patch-ARRAY['stage']<>'{}' OR stage IS NULL OR stage NOT IN ('To do','In progress','Review') THEN RAISE EXCEPTION 'Invalid stage' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage',stage,'status',CASE WHEN stage='To do' THEN 'Planned' ELSE 'In progress' END,'progress',CASE stage WHEN 'To do' THEN 0 WHEN 'In progress' THEN 50 ELSE 90 END);
 ELSIF p_action='complete' AND owner AND NOT closed THEN
 IF p_patch-ARRAY['note']<>'{}' OR (p_patch?'note' AND (jsonb_typeof(p_patch->'note')<>'string' OR length(p_patch->>'note')>500)) THEN RAISE EXCEPTION 'Invalid completion note' USING ERRCODE='22023';END IF;
 a:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.complete_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),orbit_core_adapter.people_id(p_subsidiary,mid),p_patch->>'note',clock_timestamp(),gen_random_uuid()));
 ELSIF p_action='reopen' AND creator AND (a->>'status'='Done' OR a->>'stage'='Done') THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid reopen fields' USING ERRCODE='22023';END IF;
 a:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.reopen_completed_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),orbit_core_adapter.people_id(p_subsidiary,mid),clock_timestamp(),gen_random_uuid(),CASE WHEN orbit_tenant_internal.has_historical_completion(p_subsidiary,a) THEN 'historical:'||p_subsidiary::text||':'||p_activity END));
 ELSIF p_action='reopen' AND (creator OR owner OR elevated) AND (a->>'status'='Cancelled' OR a->>'stage'='Cancelled') AND a->>'status' IS DISTINCT FROM 'Done' AND a->>'stage' IS DISTINCT FROM 'Done' THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid reopen fields' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage','To do','status','Planned','progress',0,'reopenHistory',coalesce(a->'reopenHistory','[]')||jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'by',mid,'at',clock_timestamp(),'fromStatus','Cancelled')));
 ELSIF p_action='cancel' AND (creator OR elevated) AND NOT closed THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid cancel fields' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage','Cancelled','status','Cancelled');
 ELSIF p_action='update' AND (creator OR owner OR elevated OR mid IS NOT DISTINCT FROM a->>'coLeadId') THEN
 IF p_patch-ARRAY['text']<>'{}' OR jsonb_typeof(p_patch->'text') IS DISTINCT FROM 'string' OR length(btrim(p_patch->>'text')) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Invalid update' USING ERRCODE='22023';END IF;
 target:=CASE WHEN creator THEN coalesce(nullif(a->>'ownerId',''),mid) ELSE a->>'createdBy' END;
 event:=jsonb_build_object('id',gen_random_uuid(),'by',mid,'to',target,'at',clock_timestamp(),'text',btrim(p_patch->>'text'),'acknowledged',false);
 a:=a||jsonb_build_object('activityUpdates',coalesce(a->'activityUpdates','[]')||jsonb_build_array(event));
 ELSIF p_action='ack' THEN
 IF p_patch-ARRAY['eventId']<>'{}' OR jsonb_typeof(p_patch->'eventId') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Invalid acknowledgement' USING ERRCODE='22023';END IF;
 SELECT x INTO ev FROM jsonb_array_elements(coalesce(a->'activityUpdates','[]')) x WHERE x->>'id'=p_patch->>'eventId';
 IF ev IS NULL OR ev->>'to' IS DISTINCT FROM mid OR ev->>'acknowledged'='true' THEN RAISE EXCEPTION 'ORBIT_ACK_DENIED' USING ERRCODE='42501';END IF;
 SELECT jsonb_agg(CASE WHEN x->>'id'=p_patch->>'eventId' THEN x||jsonb_build_object('acknowledged',true,'ackAt',clock_timestamp()) ELSE x END ORDER BY ord) INTO events FROM jsonb_array_elements(a->'activityUpdates') WITH ORDINALITY t(x,ord);
 a:=a||jsonb_build_object('activityUpdates',events);
 ELSE RAISE EXCEPTION 'ORBIT_ACTIVITY_COMMAND_DENIED' USING ERRCODE='42501';END IF;
 PERFORM set_config('orbit.activity_edit_activity',p_activity,true);
 PERFORM set_config('orbit.activity_edit_token',p_token::text,true);
 PERFORM orbit_tenant_internal.validate_completion_actor(w.payload->'activities'->((pos-1)::int),a,mid);
PERFORM orbit_tenant_internal.validate_completion_ack(w.payload->'activities'->((pos-1)::int),a,mid);
PERFORM orbit_tenant_internal.validate_completion_history_prefix(w.payload->'activities'->((pos-1)::int),a);
PERFORM orbit_tenant_internal.validate_activity_provenance(w.payload,jsonb_set(w.payload,ARRAY['activities',(pos-1)::text],a,false));
new_revision:=orbit_tenant_internal.persist_validated_workspace(p_subsidiary,w.revision,jsonb_set(w.payload,ARRAY['activities',(pos-1)::text],a,false));
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'activity_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision));
 PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,p_activity,auth.uid(),p_token);
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision);
END $function$
;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.recovery_candidate(p_sid uuid, p_current jsonb, p_target jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE k text; nextp jsonb:=p_current; a jsonb;b jsonb;
 mutable text[]:=ARRAY['title','type','customerId','startDate','date','time','priority','storyPoints','location','notes'];
BEGIN
 FOR k IN SELECT unnest(ARRAY['customers','activities','notes']) LOOP
  IF jsonb_typeof(p_target->k) IS DISTINCT FROM 'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x WHERE jsonb_typeof(x) IS DISTINCT FROM 'object' OR coalesce(x->>'id','')!~'^[A-Za-z0-9_-]{1,200}$') OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_target->k) x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'Invalid recovery collection';END IF;
  nextp:=jsonb_set(nextp,ARRAY[k],p_target->k);
 END LOOP;
 PERFORM orbit_tenant_internal.validate_recovery_collections(nextp); PERFORM orbit_core.validate_recovery_activity_history(p_current,nextp); PERFORM orbit_tenant_internal.validate_recovery_document_links(p_current,nextp); PERFORM orbit_tenant_internal.validate_recovery_intray_links(p_sid,p_current,nextp);
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests r WHERE r.subsidiary_id=p_sid AND r.status='Organised' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE orbit_tenant_internal.intray_strict_link_matches(x,r.id,r.activity_id))) THEN RAISE EXCEPTION 'Restore would break In-tray links';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') x WHERE coalesce(x->>'title','')='' OR coalesce(x->>'date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (coalesce(x->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') c WHERE c->>'id'=x->>'customerId')) OR (coalesce(x->>'projectId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p_current->'projects','[]')) p WHERE p->>'id'=x->>'projectId')) OR EXISTS(SELECT 1 FROM unnest(ARRAY['ownerId','coLeadId','createdBy','assignedBy']) field WHERE coalesce(x->>field,'')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_current->'members') m WHERE m->>'id'=x->>field))) THEN RAISE EXCEPTION 'Restore would introduce invalid references';END IF;
 FOR b IN SELECT value FROM jsonb_array_elements(nextp->'activities') LOOP PERFORM (b->>'date')::date;END LOOP;
 IF pg_column_size(nextp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
 RETURN nextp;
END $function$
;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.reconcile_scoped_cookies(sid uuid, payload jsonb, opening boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a jsonb; old orbit_tenant_internal.cookie_state%rowtype; aid text; own text; ttl text; st text; reasons text[]; units int; t timestamptz:=clock_timestamp(); seen_ids text[]:='{}'; 
begin
perform pg_advisory_xact_lock(hashtextextended('orbit-cookie:'||sid::text,0));
for a in select value from jsonb_array_elements(case when jsonb_typeof(payload->'activities')='array' then payload->'activities' else '[]'::jsonb end) loop
 aid:=a->>'id';own:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');ttl:=coalesce(a->>'title','Untitled');if aid is null or own is null or NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'members') x WHERE x->>'id'=own) or aid=any(seen_ids) then continue;end if;

 seen_ids:=array_append(seen_ids,aid);SELECT c.cookie_status,c.cookie_reasons,c.cookie_quarters INTO st,reasons,units FROM orbit_core.cookie_activity_condition(orbit_core_adapter.activity_deep_identity(sid,a),t,'Asia/Kuala_Lumpur') c;
 select * into old from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=aid;
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),aid,ttl,e.event,e.delta_quarters,e.reason,auth.uid()
 FROM orbit_core.cookie_reconciliation_events(old.activity_id IS NOT NULL,CASE WHEN old.member_id IS NOT NULL THEN orbit_core_adapter.people_id(sid,old.member_id) END,old.quarters,old.status,old.reasons,orbit_core_adapter.people_id(sid,own),units,st,reasons,opening,false) e ORDER BY e.event_order;
 insert into orbit_tenant_internal.cookie_state values(sid,aid,own,ttl,units,st,reasons) on conflict(subsidiary_id,activity_id) do update set member_id=excluded.member_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from orbit_tenant_internal.cookie_state where subsidiary_id=sid and not(activity_id=any(seen_ids)) loop
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),old.activity_id,old.title,e.event,e.delta_quarters,e.reason,auth.uid()
 FROM orbit_core.cookie_reconciliation_events(true,orbit_core_adapter.people_id(sid,old.member_id),old.quarters,old.status,old.reasons,NULL,NULL,NULL,NULL,false,true) e ORDER BY e.event_order;delete from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=old.activity_id;
 end loop;
end$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_capacity(p_subsidiary uuid, p_revision bigint DEFAULT NULL::bigint, p_days integer DEFAULT NULL::integer, p_points numeric DEFAULT NULL::numeric, p_recovery integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record; b orbit_tenant_internal.unified_capacity_baselines%rowtype; writing boolean:=p_revision IS NOT NULL OR p_days IS NOT NULL OR p_points IS NOT NULL OR p_recovery IS NOT NULL; sid uuid;
BEGIN
SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
sid:=CASE WHEN a.status='legacy' THEN NULL ELSE p_subsidiary END;
IF a.status<>'legacy' THEN PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary); END IF;
IF writing THEN
SELECT * INTO STRICT a FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
IF a.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
IF NOT coalesce(orbit_core.valid_capacity_baseline(p_revision,p_days,p_points,p_recovery),false) THEN RAISE EXCEPTION 'Invalid planning baseline' USING ERRCODE='22023'; END IF;
SELECT * INTO b FROM orbit_tenant_internal.update_capacity_baseline(sid,p_revision,p_days,p_points,p_recovery,auth.uid());
IF NOT FOUND THEN RAISE EXCEPTION 'Baseline changed; reload before saving' USING ERRCODE='40001'; END IF;
PERFORM orbit_tenant_internal.record_subsidiary_audit(a.email,'capacity_baseline_updated',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',b.revision,'days',b.days,'points',b.points,'recovery',b.recovery));
ELSE
SELECT * INTO b FROM orbit_tenant_internal.unified_capacity_baselines WHERE scope_key=coalesce(sid::text,'legacy') AND subsidiary_id IS NOT DISTINCT FROM sid;
IF NOT FOUND THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',30,'points',20,'recovery',0,'revision',0); END IF;
END IF;
RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'days',b.days,'points',b.points,'recovery',b.recovery,'revision',b.revision);
END $function$
;
