-- Phase 2E/F increment: explicit personal choreography and scoped executive Nudge.
-- No legacy RPC, workspace or deployment changes.
CREATE FUNCTION orbit_tenant_internal.reorder_activity_queue(p_subsidiary uuid,p_revision bigint,p_person text,p_day date,p_ids text[]) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; mid text; k text; candidates text[]; a jsonb; idx bigint; order_idx integer; out_payload jsonb; n bigint;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 mid:='m'||actor.member_slot;
 IF p_person IS DISTINCT FROM mid THEN RAISE EXCEPTION 'Only your own choreography can be arranged in this pilot' USING ERRCODE='42501';END IF;
 IF p_day IS NULL OR p_ids IS NULL OR cardinality(p_ids) NOT BETWEEN 1 AND 1000 OR array_position(p_ids,NULL) IS NOT NULL THEN RAISE EXCEPTION 'Invalid ordering' USING ERRCODE='22023';END IF;
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 SELECT coalesce(array_agg(x->>'id' ORDER BY x->>'id'),ARRAY[]::text[]) INTO candidates FROM jsonb_array_elements(w.payload->'activities') x
 WHERE (x->>'ownerId'=mid OR x->>'coLeadId'=mid OR (coalesce(x->>'ownerId','')='' AND x->>'createdBy'=mid))
 AND coalesce(x->>'status','')!~* '^(done|completed?|closed|cancelled|canceled|archived)$' AND coalesce(x->>'stage','')!~* '^(done|completed?|closed|cancelled|canceled|archived)$'
 AND ((x->>'date'~'^\\d{4}-\\d{2}-\\d{2}$' AND x->>'date'<=p_day::text) OR (x->'planDate'->>mid~'^\\d{4}-\\d{2}-\\d{2}$' AND x->'planDate'->>mid<=p_day::text));
 IF candidates IS DISTINCT FROM (SELECT array_agg(x ORDER BY x) FROM unnest(p_ids) x) OR cardinality(p_ids)<>(SELECT count(DISTINCT x) FROM unnest(p_ids) x) THEN RAISE EXCEPTION 'Queue must contain exactly the eligible activities' USING ERRCODE='42501';END IF;
 k:=mid||'|'||p_day::text;out_payload:=w.payload;
 FOR a,idx IN SELECT x,ord FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY t(x,ord) WHERE x->>'id'=ANY(p_ids) LOOP
 order_idx:=array_position(p_ids,a->>'id')-1;
 a:=a||jsonb_build_object('planOrder',coalesce(a->'planOrder','{}')||jsonb_build_object(k,order_idx),'planHistory',coalesce(a->'planHistory','[]')||jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'action','reordered','person',mid,'date',p_day,'by',mid,'rank',order_idx,'at',clock_timestamp())));
 out_payload:=jsonb_set(out_payload,ARRAY['activities',(idx-1)::text],a,false);
 END LOOP;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=out_payload,revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO n;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'activity_queue_reordered',jsonb_build_object('subsidiary_id',p_subsidiary,'person',mid,'date',p_day,'revision',n));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'revision',n);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.reorder_activity_queue(uuid,bigint,text,date,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.reorder_activity_queue(uuid,bigint,text,date,text[]) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_choreography_v1(p_subsidiary uuid,p_revision bigint,p_person text,p_day date,p_ids text[]) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.reorder_activity_queue(p_subsidiary,p_revision,p_person,p_day,p_ids)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_choreography_v1(uuid,bigint,text,date,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_choreography_v1(uuid,bigint,text,date,text[]) TO authenticated;

CREATE FUNCTION orbit_tenant_internal.scoped_nudge(p_subsidiary uuid,p_activity text,p_action text,p_mode text DEFAULT 'standard',p_message text DEFAULT NULL,p_event text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; mid text; exec_role text; a jsonb; pos bigint; recipient text; pending boolean; recent boolean; events jsonb; event jsonb; n bigint;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 mid:='m'||actor.member_slot;
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 SELECT x,ord INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_activity;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 events:=coalesce(a->'nudges','[]');
 IF p_action='send' THEN
 SELECT m.executive_role INTO exec_role FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.email=actor.email AND m.active AND m.persona='admin';
 IF exec_role IS NULL OR exec_role NOT IN ('ceo','coo') OR (p_mode='ceo_override' AND exec_role<>'ceo') THEN RAISE EXCEPTION 'CEO or COO authorisation required' USING ERRCODE='42501';END IF;
 IF p_mode IS NULL OR p_mode NOT IN ('standard','custom','ceo_override') OR p_message IS NULL OR length(btrim(p_message)) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Invalid Nudge' USING ERRCODE='22023';END IF;
 IF coalesce(a->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(a->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity closed' USING ERRCODE='42501';END IF;
 recipient:=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=recipient FOR SHARE OF m,i) THEN RAISE EXCEPTION 'No active accountable person' USING ERRCODE='42501';END IF;
 SELECT coalesce(bool_or(coalesce(x->>'seen','false')='false'),false),coalesce(bool_or((x->>'at')::timestamptz>now()-interval '24 hours'),false) INTO pending,recent FROM jsonb_array_elements(events) x WHERE x->>'to'=recipient;
 IF p_mode='standard' AND (pending OR recent) THEN RAISE EXCEPTION 'A Nudge is pending or sent in the last 24 hours' USING ERRCODE='P0001';END IF;
 event:=jsonb_build_object('id',gen_random_uuid(),'to',recipient,'from',mid,'at',now(),'availableAt',now(),'seen',false,'kind','Focus','reason',btrim(p_message),'source','ORBIT','sendMode',p_mode);
 events:=events||jsonb_build_array(event);
 ELSIF p_action='ack' THEN
 SELECT x INTO event FROM jsonb_array_elements(events) x WHERE x->>'id'=p_event;
 IF event IS NULL OR event->>'to' IS DISTINCT FROM mid OR event->>'seen'='true' THEN RAISE EXCEPTION 'ORBIT_NUDGE_ACK_DENIED' USING ERRCODE='42501';END IF;
 SELECT jsonb_agg(CASE WHEN x->>'id'=p_event THEN x||jsonb_build_object('seen',true,'ackAt',now()) ELSE x END ORDER BY ord) INTO events FROM jsonb_array_elements(events) WITH ORDINALITY t(x,ord);
 ELSE RAISE EXCEPTION 'Unknown Nudge action' USING ERRCODE='22023';END IF;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(w.payload,ARRAY['activities',(pos-1)::text,'nudges'],events,true),revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO n;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'nudge_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'nudge_id',event->>'id','revision',n));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'revision',n,'id',event->>'id','pending',pending,'recent',recent);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.scoped_nudge(uuid,text,text,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.scoped_nudge(uuid,text,text,text,text,text) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_nudge_v1(p_subsidiary uuid,p_activity text,p_action text,p_mode text DEFAULT 'standard',p_message text DEFAULT NULL,p_event text DEFAULT NULL) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.scoped_nudge(p_subsidiary,p_activity,p_action,p_mode,p_message,p_event)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_nudge_v1(uuid,text,text,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_nudge_v1(uuid,text,text,text,text,text) TO authenticated;
