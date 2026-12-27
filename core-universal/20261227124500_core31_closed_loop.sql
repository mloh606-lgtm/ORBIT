CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_completion_ack(p_old jsonb, p_new jsonb, p_actor text)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE ov jsonb:=p_old->'completion'; nv jsonb:=p_new->'completion';
BEGIN
IF ov IS NOT DISTINCT FROM nv THEN RETURN; END IF;
IF nv ? 'closure' AND nv->'closure' IS DISTINCT FROM ov->'closure' THEN
 IF ov ? 'closure' OR NOT (coalesce(p_old->>'stage'='Done',false) OR coalesce(p_old->>'status'='Done',false))
 OR NOT (coalesce(p_new->>'stage'='Done',false) OR coalesce(p_new->>'status'='Done',false))
 OR p_actor IS NULL OR p_actor IS DISTINCT FROM p_old->>'createdBy'
 OR jsonb_typeof(nv->'closure') IS DISTINCT FROM 'object'
 OR (nv->'closure') - ARRAY['by','at'] <> '{}'::jsonb
 OR nv->'closure'->>'by' IS DISTINCT FROM p_actor
 OR nullif(nv->'closure'->>'at','') IS NULL
 OR abs(extract(epoch FROM (clock_timestamp()-(nv->'closure'->>'at')::timestamptz)))>600
 OR nullif(ov->>'id','') IS NULL
 THEN RAISE EXCEPTION 'Formal creator acceptance denied' USING ERRCODE='42501'; END IF;
ELSIF ov ? 'closure' AND NOT (nv ? 'closure') AND NOT (NOT (coalesce(p_old->>'stage'='Done',false) OR coalesce(p_old->>'status'='Done',false)) AND (coalesce(p_new->>'stage'='Done',false) OR coalesce(p_new->>'status'='Done',false))) THEN RAISE EXCEPTION 'Acceptance evidence is immutable' USING ERRCODE='42501';
END IF;
IF NOT (coalesce(p_old->>'stage'='Done',false) OR coalesce(p_old->>'status'='Done',false)) AND (coalesce(p_new->>'stage'='Done',false) OR coalesce(p_new->>'status'='Done',false)) THEN RETURN; END IF;
IF ov IS NULL OR nv IS NULL OR p_actor IS NULL OR p_actor NOT IN (coalesce(ov->>'to',''),coalesce(p_old->>'createdBy','')) OR nv-ARRAY['seen','ackBy','closure'] IS DISTINCT FROM ov-ARRAY['seen','ackBy','closure'] OR (nv->'seen' IS DISTINCT FROM ov->'seen' AND (ov->>'to' IS DISTINCT FROM p_actor OR nv->'seen' IS DISTINCT FROM 'true'::jsonb)) OR jsonb_typeof(coalesce(nv->'ackBy','[]'::jsonb)) IS DISTINCT FROM 'array' OR NOT coalesce(nv->'ackBy','[]'::jsonb) @> coalesce(ov->'ackBy','[]'::jsonb) OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(nv->'ackBy','[]'::jsonb)) x WHERE x IS DISTINCT FROM p_actor AND NOT coalesce(ov->'ackBy','[]'::jsonb)?x) THEN RAISE EXCEPTION 'Completion acknowledgement denied' USING ERRCODE='42501'; END IF;
END $function$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_completion_actor(p_old jsonb, p_new jsonb, p_actor text)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE was_done boolean; now_done boolean; ev jsonb; h_old jsonb:=coalesce(p_old->'completionHistory','[]'); h_new jsonb:=coalesce(p_new->'completionHistory','[]'); r_old jsonb:=coalesce(p_old->'reopenHistory','[]'); r_new jsonb:=coalesce(p_new->'reopenHistory','[]'); c jsonb:=p_new->'completion';
BEGIN
was_done:=coalesce(p_old->>'stage'='Done',false) OR coalesce(p_old->>'status'='Done',false);
now_done:=coalesce(p_new->>'stage'='Done',false) OR coalesce(p_new->>'status'='Done',false);
IF NOT was_done AND now_done THEN
IF p_actor IS NULL OR p_actor IS DISTINCT FROM coalesce(nullif(p_old->>'ownerId',''),p_old->>'createdBy') OR p_new->'completion'->>'by' IS DISTINCT FROM p_actor THEN RAISE EXCEPTION 'Only the accountable owner may complete' USING ERRCODE='42501'; END IF;
IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR nullif(c->>'id','') IS NULL OR c->>'id' IS NOT DISTINCT FROM p_old->'completion'->>'id' OR c ? 'closure' OR c ? 'ackBy' OR c->'seen' IS DISTINCT FROM 'false'::jsonb OR c->>'to' IS DISTINCT FROM p_old->>'createdBy' OR EXISTS(SELECT 1 FROM jsonb_array_elements(h_old) x WHERE x->>'id'=c->>'id') OR h_new IS DISTINCT FROM h_old||jsonb_build_array(c) OR r_new IS DISTINCT FROM r_old THEN RAISE EXCEPTION 'Fresh completion submission required' USING ERRCODE='42501'; END IF;
ELSIF was_done AND NOT now_done THEN
IF p_actor IS NULL OR p_actor IS DISTINCT FROM p_old->>'createdBy' OR p_new->'completion' IS DISTINCT FROM p_old->'completion' OR coalesce(p_new->'reopenHistory','[]'::jsonb)=coalesce(p_old->'reopenHistory','[]'::jsonb) THEN RAISE EXCEPTION 'Recorded creator reopening required' USING ERRCODE='42501'; END IF;
IF jsonb_typeof(r_new) IS DISTINCT FROM 'array' OR jsonb_array_length(r_new)<>jsonb_array_length(r_old)+1 OR h_new IS DISTINCT FROM h_old THEN RAISE EXCEPTION 'Exactly one reopening decision required' USING ERRCODE='42501'; END IF;
ev:=r_new->(jsonb_array_length(r_old));
IF p_new->>'stage' NOT IN ('Backlog','To do','In progress','Review') OR ev->>'by' IS DISTINCT FROM p_actor OR ev->>'stage' IS DISTINCT FROM p_new->>'stage' OR nullif(ev->>'id','') IS NULL OR nullif(ev->>'at','') IS NULL OR length(btrim(coalesce(ev->>'reason',''))) NOT BETWEEN 1 AND 500 OR (p_old->'completion' IS NOT NULL AND ev->'priorCompletion' IS DISTINCT FROM p_old->'completion') OR (nullif(p_old->'completion'->>'id','') IS NOT NULL AND ev->>'completionId' IS DISTINCT FROM p_old->'completion'->>'id') THEN RAISE EXCEPTION 'Creator reopening reason and preserved evidence required' USING ERRCODE='42501'; END IF;
ELSIF h_new IS DISTINCT FROM h_old OR (r_new IS DISTINCT FROM r_old AND NOT (coalesce(p_old->>'stage','')='Cancelled' AND p_new->>'stage'='To do')) THEN RAISE EXCEPTION 'Completion history can change only during a completion or reopening' USING ERRCODE='42501';
END IF;
END $function$;

CREATE OR REPLACE FUNCTION orbit_core_adapter.map_event(p_sid uuid, p_event jsonb, p_fields text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.people_id(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.people_id(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
IF jsonb_typeof(a->'checklist')='array' THEN a:=jsonb_set(a,ARRAY['checklist'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,ARRAY['by']) ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements(a->'checklist') WITH ORDINALITY z(e,ord))); END IF;
IF jsonb_typeof(a->'closure')='object' THEN a:=jsonb_set(a,'{closure}',orbit_core_adapter.map_event(p_sid,a->'closure',ARRAY['by'])); END IF;
IF jsonb_typeof(a->'priorCompletion')='object' THEN a:=jsonb_set(a,'{priorCompletion}',orbit_core_adapter.map_event(p_sid,a->'priorCompletion',ARRAY['by','to'])); END IF;
RETURN a;
END $function$;

CREATE OR REPLACE FUNCTION orbit_core_adapter.map_legacy_event(p_sid uuid, p_event jsonb, p_fields text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE k text; v text; a jsonb:=p_event;
BEGIN
IF jsonb_typeof(a) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid event'; END IF;
FOREACH k IN ARRAY p_fields LOOP v:=a->>k; IF nullif(v,'') IS NOT NULL THEN a:=jsonb_set(a,ARRAY[k],to_jsonb(orbit_core_adapter.member_slot(p_sid,v)::text)); END IF; END LOOP;
IF a ? 'ackBy' THEN a:=jsonb_set(a,ARRAY['ackBy'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.member_slot(p_sid,x)::text ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements_text(a->'ackBy') WITH ORDINALITY z(x,ord))); END IF;
IF jsonb_typeof(a->'checklist')='array' THEN a:=jsonb_set(a,ARRAY['checklist'],(SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,ARRAY['by']) ORDER BY ord),'[]'::jsonb) FROM jsonb_array_elements(a->'checklist') WITH ORDINALITY z(e,ord))); END IF;
IF jsonb_typeof(a->'closure')='object' THEN a:=jsonb_set(a,'{closure}',orbit_core_adapter.map_legacy_event(p_sid,a->'closure',ARRAY['by'])); END IF;
IF jsonb_typeof(a->'priorCompletion')='object' THEN a:=jsonb_set(a,'{priorCompletion}',orbit_core_adapter.map_legacy_event(p_sid,a->'priorCompletion',ARRAY['by','to'])); END IF;
RETURN a;
END $function$;

CREATE OR REPLACE FUNCTION orbit_core.validate_completion_ack(p_old jsonb, p_new jsonb, p_actor uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
PERFORM orbit_tenant_internal.validate_completion_ack(p_old,p_new,p_actor::text);
END $function$;

CREATE OR REPLACE FUNCTION orbit_core.validate_completion_actor(p_old jsonb, p_new jsonb, p_actor uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
PERFORM orbit_tenant_internal.validate_completion_actor(p_old,p_new,p_actor::text);
END $function$;

CREATE OR REPLACE FUNCTION orbit_core.complete_activity(p_old jsonb, p_actor uuid, p_note text, p_now timestamp with time zone, p_event uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE e jsonb; a jsonb;
BEGIN
IF p_actor IS NULL OR p_actor::text IS DISTINCT FROM coalesce(nullif(p_old->>'ownerId',''),p_old->>'createdBy') OR coalesce(p_old->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_old->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Completion denied' USING ERRCODE='42501'; END IF;
IF length(coalesce(p_note,''))>500 OR p_now IS NULL OR p_event IS NULL THEN RAISE EXCEPTION 'Invalid completion' USING ERRCODE='22023'; END IF;
e:=jsonb_build_object('id',p_event,'by',p_actor,'to',(p_old->>'createdBy')::uuid,'at',p_now,'note',coalesce(p_note,''),'seen',false,'checklist',CASE WHEN jsonb_typeof(p_old->'checklist')='array' THEN p_old->'checklist' ELSE '[]'::jsonb END);
a:=p_old||jsonb_build_object('stage','Done','status','Done','progress',100,'completion',e,'completionHistory',coalesce(p_old->'completionHistory','[]')||jsonb_build_array(e));
PERFORM orbit_core.validate_completion_actor(p_old,a,p_actor);
PERFORM orbit_core.validate_completion_ack(p_old,a,p_actor);
PERFORM orbit_core.validate_completion_history_prefix(p_old,a);
RETURN a;
END $function$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.lifecycle(p_subsidiary uuid, p_expected_revision bigint, p_activity text, p_token uuid, p_action text, p_patch jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; pos bigint; mid text; elevated boolean; creator boolean; owner boolean; closed boolean; event jsonb; new_owner text; new_revision bigint; stage text; events jsonb; ev jsonb; target text;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_people_actor(p_subsidiary);
 SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:=orbit_core_adapter.member_slot(p_subsidiary,actor.people_id::text);
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_expected_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 IF p_patch IS NULL OR jsonb_typeof(p_patch)<>'object' OR p_action IS NULL THEN RAISE EXCEPTION 'Invalid activity command' USING ERRCODE='22023';END IF;
 SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=p_activity;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read l WHERE l.subsidiary_id=p_subsidiary AND l.activity_id=p_activity AND l.holder_uid=auth.uid() AND l.holder_people_id=actor.people_id AND l.tab_token=p_token AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_REQUIRED' USING ERRCODE='42501';END IF;
 elevated:=actor.persona IN ('admin','lead','pm');creator:=actor.people_id=orbit_core_adapter.people_id(p_subsidiary,a->>'createdBy');owner:=actor.people_id=orbit_core_adapter.people_id(p_subsidiary,coalesce(nullif(a->>'ownerId',''),a->>'createdBy'));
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
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND i.people_id=orbit_core_adapter.people_id(p_subsidiary,new_owner) FOR SHARE OF m,i) OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=new_owner) THEN RAISE EXCEPTION 'ORBIT_ASSIGNMENT_DENIED' USING ERRCODE='42501';END IF;
 a:=a||jsonb_build_object('ownerId',new_owner,'assignedBy',mid);
 ELSIF p_action='progress' AND (owner OR mid IS NOT DISTINCT FROM a->>'coLeadId' OR elevated) AND NOT closed THEN
 stage:=p_patch->>'stage';IF p_patch-ARRAY['stage']<>'{}' OR stage IS NULL OR stage NOT IN ('To do','In progress','Review') THEN RAISE EXCEPTION 'Invalid stage' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage',stage,'status',CASE WHEN stage='To do' THEN 'Planned' ELSE 'In progress' END,'progress',CASE stage WHEN 'To do' THEN 0 WHEN 'In progress' THEN 50 ELSE 90 END);
 ELSIF p_action='complete' AND owner AND NOT closed THEN
 IF p_patch-ARRAY['note']<>'{}' OR (p_patch?'note' AND (jsonb_typeof(p_patch->'note')<>'string' OR length(p_patch->>'note')>500)) THEN RAISE EXCEPTION 'Invalid completion note' USING ERRCODE='22023';END IF;
 a:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.complete_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),actor.people_id,p_patch->>'note',clock_timestamp(),gen_random_uuid()));
 ELSIF p_action='accept' AND creator AND (a->>'status'='Done' OR a->>'stage'='Done') THEN
 IF p_patch<>'{}' OR a->'completion'->>'id' IS NULL OR a->'completion' ? 'closure' THEN RAISE EXCEPTION 'Invalid closure decision' USING ERRCODE='42501';END IF;
 a:=jsonb_set(a,'{completion,closure}',jsonb_build_object('by',mid,'at',clock_timestamp()));
 ELSIF p_action='reopen' AND creator AND (a->>'status'='Done' OR a->>'stage'='Done') THEN
 IF p_patch-ARRAY['reason']<>'{}' OR jsonb_typeof(p_patch->'reason') IS DISTINCT FROM 'string' OR length(btrim(p_patch->>'reason')) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Reopening reason required' USING ERRCODE='22023';END IF;
 event:=jsonb_build_object('id',gen_random_uuid(),'by',mid,'at',clock_timestamp(),'stage','To do','reason',btrim(p_patch->>'reason'),'completionId',coalesce(a->'completion'->>'id',''));
 IF a->'completion' IS NOT NULL THEN event:=event||jsonb_build_object('priorCompletion',a->'completion');END IF;
 IF nullif(a->'completion'->>'id','') IS NULL THEN
 IF NOT orbit_tenant_internal.has_historical_completion(p_subsidiary,a) THEN RAISE EXCEPTION 'Completion evidence required' USING ERRCODE='42501';END IF;
 event:=event||jsonb_build_object('historicalCompletionRef','historical:'||p_subsidiary::text||':'||p_activity);
 END IF;
 a:=a||jsonb_build_object('stage','To do','status','Planned','progress',0,'reopenHistory',coalesce(a->'reopenHistory','[]')||jsonb_build_array(event));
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
new_revision:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,orbit_core_adapter.canonical_workspace_payload(p_subsidiary,jsonb_set(w.payload,ARRAY['activities',(pos-1)::text],a,false)));
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'activity_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision));
 PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,p_activity,auth.uid(),p_token);
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision);
END $function$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_write(p_subsidiary uuid, p_expected_revision bigint, p_payload jsonb, p_edit_activity text DEFAULT NULL::text, p_edit_token uuid DEFAULT NULL::uuid)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; oldp jsonb; nextp jsonb; prev jsonb; nxt jsonb; mid text; aid text; key text; v jsonb; ov jsonb; nv jsonb; ev jsonb; oldev jsonb; target text; i integer; len integer; elevated boolean; creator boolean; owner boolean; eligible boolean; is_open boolean; ordinary text[]:=ARRAY['title','type','customerId','startDate','date','time','ownerId','coLeadId','assignedBy','stage','status','priority','storyPoints','progress','sprintId','dependsOn','blocked','location','notes','projectId','checklist']; special text[]:=ARRAY['planDate','planOrder','planHistory','nudges','completion','completionHistory','reopenHistory','checklistHistory']; changed boolean; new_revision bigint;
BEGIN
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='legacy') THEN
  IF p_edit_activity IS NULL AND p_edit_token IS NULL THEN RETURN public.orbit_write_workspace(p_expected_revision,p_payload);END IF;
  IF p_edit_activity IS NULL OR p_edit_token IS NULL THEN RAISE EXCEPTION 'Incomplete editing lease' USING ERRCODE='42501';END IF;
  RETURN public.orbit_write_workspace_locked(p_expected_revision,p_payload,p_edit_activity,p_edit_token);
 END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 mid:='m'||actor.member_slot; elevated:=actor.persona IN ('admin','lead','pm');
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
 IF w.revision IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR pg_column_size(p_payload)>3000000 THEN RAISE EXCEPTION 'Invalid workspace payload' USING ERRCODE='22023'; END IF;
 oldp:=orbit_tenant_internal.shared_ui_normalize(w.payload); nextp:=p_payload; IF coalesce(nextp->'privateDocuments','[]'::jsonb) <> '[]'::jsonb AND nextp->'privateDocuments' IS DISTINCT FROM oldp->'privateDocuments' THEN RAISE EXCEPTION 'Protected documents require document commands' USING ERRCODE='42501'; END IF; nextp:=nextp-'privateDocuments'; IF oldp?'privateDocuments' THEN nextp:=jsonb_set(nextp,'{privateDocuments}',oldp->'privateDocuments'); END IF;
 IF oldp-ARRAY['activities','customers','notes','sprints','salesTargets'] IS DISTINCT FROM nextp-ARRAY['activities','customers','notes','sprints','salesTargets'] THEN RAISE EXCEPTION 'Protected registry or roster cannot be replaced by the shared UI' USING ERRCODE='42501'; END IF;
 IF actor.persona<>'admin' AND oldp-'activities' IS DISTINCT FROM nextp-'activities' THEN RAISE EXCEPTION 'Only administrators can maintain shared master records' USING ERRCODE='42501'; END IF;
 FOREACH key IN ARRAY ARRAY['members','customers','activities','notes','sprints','salesTargets'] LOOP
  IF key='salesTargets' AND NOT nextp?key THEN CONTINUE; END IF;
  IF jsonb_typeof(nextp->key) IS DISTINCT FROM 'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->key) x WHERE jsonb_typeof(x) IS DISTINCT FROM 'object' OR coalesce(x->>'id','')!~'^[A-Za-z0-9_-]{1,200}$') OR EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->key) x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'Invalid or duplicate record ID in %',key USING ERRCODE='22023'; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') x WHERE jsonb_typeof(x->'name') IS DISTINCT FROM 'string' OR length(btrim(x->>'name')) NOT BETWEEN 1 AND 500) THEN RAISE EXCEPTION 'Invalid customer' USING ERRCODE='22023';END IF;
 FOR prev,nxt IN SELECT a.v,b.v FROM jsonb_array_elements(oldp->'activities') a(v) FULL JOIN jsonb_array_elements(nextp->'activities') b(v) ON a.v->>'id'=b.v->>'id' WHERE a.v IS DISTINCT FROM b.v LOOP
  aid:=coalesce(nxt->>'id',prev->>'id'); creator:=coalesce(prev->>'createdBy'=mid,false); owner:=coalesce(coalesce(nullif(prev->>'ownerId',''),prev->>'createdBy')=mid,false);
  eligible:=owner OR coalesce(prev->>'coLeadId'=mid,false); is_open:=NOT(coalesce(prev->>'stage','') IN ('Done','Cancelled') OR coalesce(prev->>'status','') IN ('Done','Cancelled'));
  IF nxt IS NULL THEN
    IF NOT creator OR NOT is_open OR prev? 'sourceIntrayId' OR EXISTS(SELECT 1 FROM unnest(special||ARRAY['activityUpdates']) k WHERE prev?k AND prev->k NOT IN ('[]','{}','null')) THEN RAISE EXCEPTION 'Activity history must be preserved; cancel instead' USING ERRCODE='42501'; END IF;
  ELSIF prev IS NULL THEN
    IF nxt-ordinary-ARRAY['id','createdBy','createdAt']<>'{}' OR nxt->>'createdBy' IS DISTINCT FROM mid OR nxt->>'assignedBy' IS DISTINCT FROM mid OR coalesce(nxt->>'ownerId','')='' OR nxt->>'createdAt' IS NULL OR abs(extract(epoch from (now()-(nxt->>'createdAt')::timestamptz)))>600 OR nxt->>'stage' IN ('Done','Cancelled') OR (NOT elevated AND (nxt->>'ownerId' IS DISTINCT FROM mid OR coalesce(nxt->>'coLeadId','') NOT IN ('',mid))) THEN RAISE EXCEPTION 'Invalid activity creation or assignment' USING ERRCODE='42501'; END IF;
    IF EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(nxt->'checklist','[]')) x WHERE x->'done' IS DISTINCT FROM 'false' OR x-ARRAY['id','text','done']<>'{}') THEN RAISE EXCEPTION 'Invalid new checklist' USING ERRCODE='42501'; END IF;
  ELSE
    PERFORM orbit_tenant_internal.validate_completion_actor(prev,nxt,mid);
PERFORM orbit_tenant_internal.validate_completion_ack(prev,nxt,mid);
PERFORM orbit_tenant_internal.validate_completion_history_prefix(prev,nxt);
IF nxt-ordinary-special IS DISTINCT FROM prev-ordinary-special THEN RAISE EXCEPTION 'Activity provenance and recorded updates are immutable' USING ERRCODE='42501'; END IF;
    IF nxt-ARRAY['completion','completionHistory','reopenHistory','checklistHistory','planHistory','planDate','planOrder','nudges'] IS DISTINCT FROM prev-ARRAY['completion','completionHistory','reopenHistory','checklistHistory','planHistory','planDate','planOrder','nudges'] THEN
      IF NOT (creator OR elevated) AND (NOT eligible OR nxt-ARRAY['stage','status','progress','blocked','notes','checklist']-special IS DISTINCT FROM prev-ARRAY['stage','status','progress','blocked','notes','checklist']-special) THEN RAISE EXCEPTION 'Activity edit not permitted' USING ERRCODE='42501'; END IF;
      IF nxt->'assignedBy' IS DISTINCT FROM prev->'assignedBy' AND (NOT elevated OR nxt->>'assignedBy' IS DISTINCT FROM mid OR (nxt->'ownerId' IS NOT DISTINCT FROM prev->'ownerId' AND nxt->'coLeadId' IS NOT DISTINCT FROM prev->'coLeadId')) THEN RAISE EXCEPTION 'Assignment attribution cannot be forged' USING ERRCODE='42501'; END IF;
      IF (nxt->'ownerId' IS DISTINCT FROM prev->'ownerId' OR nxt->'coLeadId' IS DISTINCT FROM prev->'coLeadId') AND (NOT elevated OR nxt->>'assignedBy' IS DISTINCT FROM mid) THEN RAISE EXCEPTION 'Assignment requires a lead or administrator' USING ERRCODE='42501'; END IF;
    END IF;
    IF nxt->>'stage'='Cancelled' AND prev->>'stage'<>'Cancelled' AND NOT(creator OR elevated) THEN RAISE EXCEPTION 'Only the creator or a lead may cancel' USING ERRCODE='42501'; END IF;
    IF NOT is_open AND nxt-ARRAY['stage','status','progress','completion','reopenHistory']-special IS DISTINCT FROM prev-ARRAY['stage','status','progress','completion','reopenHistory']-special THEN RAISE EXCEPTION 'Closed activity details cannot be changed' USING ERRCODE='42501'; END IF;
    -- Assignees can tick existing items; only an authorised creator may
    -- change checklist content. New/changed receipt attribution is their own.
    IF nxt->'checklist' IS DISTINCT FROM prev->'checklist' THEN
     IF jsonb_typeof(nxt->'checklist') IS DISTINCT FROM 'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(nxt->'checklist') x WHERE coalesce(x->>'id','')!~'^[A-Za-z0-9_-]{1,200}$' OR jsonb_typeof(x->'text') IS DISTINCT FROM 'string' OR jsonb_typeof(x->'done') IS DISTINCT FROM 'boolean') OR EXISTS(SELECT 1 FROM jsonb_array_elements(nxt->'checklist') x GROUP BY x->>'id' HAVING count(*)>1) THEN RAISE EXCEPTION 'Invalid checklist';END IF;
     FOR ov,nv IN SELECT a.x,b.x FROM jsonb_array_elements(coalesce(prev->'checklist','[]')) a(x) FULL JOIN jsonb_array_elements(nxt->'checklist') b(x) ON a.x->>'id'=b.x->>'id' WHERE a.x IS DISTINCT FROM b.x LOOP
      IF ov IS NULL OR nv IS NULL OR ov->>'text' IS DISTINCT FROM nv->>'text' THEN
       IF NOT(creator OR elevated) OR (ov IS NULL AND (nv->'done' IS DISTINCT FROM 'false' OR nv-ARRAY['id','text','done']<>'{}')) THEN RAISE EXCEPTION 'Checklist content edit denied' USING ERRCODE='42501';END IF;
      ELSIF NOT eligible OR nv->>'by' IS DISTINCT FROM mid OR nv-ARRAY['done','by','at'] IS DISTINCT FROM ov-ARRAY['done','by','at'] OR nv->'done' IS NOT DISTINCT FROM ov->'done' THEN RAISE EXCEPTION 'Only an assigned member may tick their checklist' USING ERRCODE='42501';END IF;
     END LOOP;
    END IF;
    -- Histories have append-only prefixes; the actor cannot forge a colleague.
    FOREACH key IN ARRAY ARRAY['completionHistory','reopenHistory','checklistHistory','planHistory'] LOOP
      ov:=coalesce(prev->key,'[]'); nv:=coalesce(nxt->key,'[]');
      IF ov=nv THEN CONTINUE; END IF;
      IF jsonb_typeof(nv) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid history' USING ERRCODE='22023'; END IF;
      len:=jsonb_array_length(ov);
      IF jsonb_array_length(nv)<len OR EXISTS(SELECT 1 FROM jsonb_array_elements(ov) WITH ORDINALITY z(x,n) WHERE x IS DISTINCT FROM nv->((n-1)::int)) OR jsonb_array_length(nv)>len+2 THEN RAISE EXCEPTION 'Recorded history is append-only' USING ERRCODE='42501'; END IF;
      FOR ev IN SELECT x FROM jsonb_array_elements(nv) WITH ORDINALITY z(x,n) WHERE n>len LOOP
       IF ev->>'by' IS DISTINCT FROM mid OR ev->>'at' IS NULL THEN RAISE EXCEPTION 'History actor mismatch' USING ERRCODE='42501'; END IF;
       IF key='completionHistory' AND (NOT owner OR NOT is_open OR ev IS DISTINCT FROM nxt->'completion') THEN RAISE EXCEPTION 'Only the accountable owner may complete' USING ERRCODE='42501'; END IF;
       IF key='reopenHistory' AND (NOT creator OR is_open OR NOT (orbit_tenant_internal.valid_reopen_reference(p_subsidiary,prev,ev))) THEN RAISE EXCEPTION 'Only the creator may reopen a completed activity' USING ERRCODE='42501'; END IF;
       IF key='checklistHistory' AND (NOT eligible OR NOT is_open) THEN RAISE EXCEPTION 'Only assigned members may update a checklist' USING ERRCODE='42501'; END IF;
       IF key='planHistory' AND (NOT is_open OR coalesce(ev->>'person','') NOT IN (coalesce(prev->>'ownerId',''),coalesce(prev->>'coLeadId',''),coalesce(prev->>'createdBy','')) OR (ev->>'person'<>mid AND NOT(creator OR elevated OR coalesce(prev->>'assignedBy'=mid,false)))) THEN RAISE EXCEPTION 'Plan history not permitted' USING ERRCODE='42501'; END IF;
      END LOOP;
    END LOOP;
    IF nxt->>'stage'='Done' AND prev->>'stage'<>'Done' THEN
      ev:=nxt->'completion';
      IF NOT owner OR NOT is_open OR ev IS NULL OR ev->>'by' IS DISTINCT FROM mid OR ev->>'to' IS DISTINCT FROM prev->>'createdBy' OR ev->'seen' IS DISTINCT FROM 'false' OR ev?'ackBy' OR coalesce(nxt->'completionHistory','[]')=coalesce(prev->'completionHistory','[]') OR coalesce(length(ev->>'note'),0)>500 THEN RAISE EXCEPTION 'Use accountable completion and notification' USING ERRCODE='42501'; END IF;
    ELSIF prev->>'stage'='Done' AND nxt->>'stage'<>'Done' THEN
      IF NOT creator OR coalesce(nxt->'reopenHistory','[]')=coalesce(prev->'reopenHistory','[]') OR nxt->'completion' IS DISTINCT FROM prev->'completion' THEN RAISE EXCEPTION 'Recorded reopen required' USING ERRCODE='42501'; END IF;
    ELSIF nxt->'completion' IS DISTINCT FROM prev->'completion' THEN
      PERFORM orbit_tenant_internal.validate_completion_ack(prev-'status',nxt-'status',mid);
    END IF;
    FOREACH key IN ARRAY ARRAY['planDate','planOrder'] LOOP
      FOR target,ov,nv IN SELECT coalesce(a.k,b.k),a.v,b.v FROM jsonb_each(coalesce(prev->key,'{}')) a(k,v) FULL JOIN jsonb_each(coalesce(nxt->key,'{}')) b(k,v) USING(k) WHERE a.v IS DISTINCT FROM b.v LOOP
        IF key='planOrder' THEN IF target!~'^m[0-9]+\|[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (nv IS NOT NULL AND (jsonb_typeof(nv)<>'number' OR (nv::text)::numeric<0)) THEN RAISE EXCEPTION 'Invalid plan order'; END IF;target:=split_part(target,'|',1);
        ELSIF nv IS NOT NULL AND (jsonb_typeof(nv)<>'string' OR trim(both '"' from nv::text)!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR (trim(both '"' from nv::text))::date>(nxt->>'date')::date) THEN RAISE EXCEPTION 'Invalid plan date'; END IF;
        IF NOT is_open OR target NOT IN (coalesce(nullif(prev->>'ownerId',''),prev->>'createdBy'),coalesce(prev->>'coLeadId','')) OR (target<>mid AND NOT (creator OR elevated OR coalesce(prev->>'assignedBy'=mid,false))) THEN RAISE EXCEPTION 'Plan ownership denied' USING ERRCODE='42501';END IF;
      END LOOP;
    END LOOP;
    -- Nudges from FOREWARD/scoped executive commands are immutable. Existing
    -- recipient responses may change only response fields. New ordinary nudges
    -- must be standard, attributable and meet the existing 24-hour safeguard.
    ov:=coalesce(prev->'nudges','[]');nv:=coalesce(nxt->'nudges','[]');
    IF ov IS DISTINCT FROM nv THEN
      IF jsonb_typeof(nv) IS DISTINCT FROM 'array' OR jsonb_array_length(nv)<jsonb_array_length(ov) OR jsonb_array_length(nv)>jsonb_array_length(ov)+1 THEN RAISE EXCEPTION 'Invalid Nudge history' USING ERRCODE='42501';END IF;
      FOR i IN 0..jsonb_array_length(nv)-1 LOOP
        ev:=nv->i;oldev:=ov->i;
        IF ev IS NOT DISTINCT FROM oldev THEN CONTINUE; END IF;
        IF oldev IS NULL THEN
          IF NOT is_open OR NOT (creator OR actor.persona='admin' OR coalesce(prev->>'assignedBy'=mid,false)) OR ev-ARRAY['id','to','from','at','availableAt','seen','kind','accountability','reason']<>'{}' OR ev->>'from' IS DISTINCT FROM mid OR ev->'seen' IS DISTINCT FROM 'false' OR ev->>'at' IS NULL OR abs(extract(epoch from (now()-(ev->>'at')::timestamptz)))>600 OR ev->>'availableAt' IS NULL OR (ev->>'availableAt')::timestamptz < now()-interval '10 minutes' OR (ev->>'availableAt')::timestamptz > ((nxt->>'date')::date+1)::timestamp AT TIME ZONE 'Asia/Kuala_Lumpur' AND (ev->>'availableAt')::timestamptz > now()+interval '10 minutes' OR length(coalesce(ev->>'reason','')) NOT BETWEEN 1 AND 280 OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=ev->>'to') OR coalesce(ev->>'to','!') NOT IN (coalesce(nullif(prev->>'ownerId',''),prev->>'createdBy',''),coalesce(prev->>'coLeadId','')) OR EXISTS(SELECT 1 FROM jsonb_array_elements(ov) n WHERE n->>'to'=ev->>'to' AND (n->>'seen' IS DISTINCT FROM 'true' OR greatest((n->>'at')::timestamptz,(n->>'availableAt')::timestamptz)>now()-interval '24 hours')) THEN RAISE EXCEPTION 'Nudge authorisation or safeguard denied' USING ERRCODE='42501';END IF;
        ELSE
          IF oldev->>'to' IS DISTINCT FROM mid OR oldev->>'seen'='true' OR greatest((oldev->>'at')::timestamptz,(oldev->>'availableAt')::timestamptz)>now() OR ev-ARRAY['seen','seenAt','response','snoozeUntil','progressAtAcceptance'] IS DISTINCT FROM oldev-ARRAY['seen','seenAt','response','snoozeUntil','progressAtAcceptance'] THEN RAISE EXCEPTION 'Only the recipient may respond to a pending Nudge' USING ERRCODE='42501'; END IF;
        END IF;
      END LOOP;
    END IF;
  END IF;
  -- Any ordinary edit/delete requires the valid tab lease. Plan, Nudge and
  -- completion receipt operations do not silently steal a concurrent editor.
  IF prev IS NOT NULL AND (nxt IS NULL OR nxt-special IS DISTINCT FROM prev-special OR nxt->'completionHistory' IS DISTINCT FROM prev->'completionHistory' OR nxt->'reopenHistory' IS DISTINCT FROM prev->'reopenHistory' OR nxt->'checklistHistory' IS DISTINCT FROM prev->'checklistHistory') THEN
    IF p_edit_activity IS DISTINCT FROM aid OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read l WHERE l.subsidiary_id=p_subsidiary AND l.activity_id=aid AND l.holder_uid=auth.uid() AND l.holder_people_id=(SELECT i.people_id FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=auth.uid()) AND l.tab_token=p_edit_token AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: An active editing lease is required' USING ERRCODE='42501'; END IF;
  END IF;
  IF nxt IS NOT NULL THEN
    IF jsonb_typeof(nxt->'title') IS DISTINCT FROM 'string' OR length(btrim(nxt->>'title')) NOT BETWEEN 1 AND 250 OR coalesce(nxt->>'date','')!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR coalesce(nxt->>'stage','') NOT IN ('Backlog','To do','In progress','Review','Done','Cancelled') THEN RAISE EXCEPTION 'Invalid activity details' USING ERRCODE='22023';END IF;
    PERFORM (nxt->>'date')::date;
    IF nxt->>'status' IS DISTINCT FROM (CASE WHEN nxt->>'stage'='Done' THEN 'Done' WHEN nxt->>'stage'='Cancelled' THEN 'Cancelled' WHEN nxt->>'stage' IN ('In progress','Review') THEN 'In progress' ELSE 'Planned' END) THEN RAISE EXCEPTION 'Activity status mismatch'; END IF;
    IF jsonb_typeof(nxt->'progress') IS DISTINCT FROM 'number' OR (nxt->>'progress')::numeric NOT BETWEEN 0 AND 100 OR (nxt->>'stage'='Done' AND (nxt->>'progress')::numeric<>100) THEN RAISE EXCEPTION 'Invalid progress'; END IF;
    FOREACH key IN ARRAY ARRAY['ownerId','coLeadId'] LOOP
      IF (prev IS NULL OR prev->key IS DISTINCT FROM nxt->key) AND coalesce(nxt->>key,'')<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=nxt->>key FOR SHARE OF m,i) THEN RAISE EXCEPTION 'ORBIT_ASSIGNMENT_DENIED' USING ERRCODE='42501';END IF;
    END LOOP;
    IF (prev IS NULL OR nxt->'projectId' IS DISTINCT FROM prev->'projectId') AND coalesce(nxt->>'projectId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(oldp->'projects','[]')) x WHERE x->>'id'=nxt->>'projectId' AND x->>'status' IS DISTINCT FROM 'Archived') AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') x CROSS JOIN LATERAL jsonb_array_elements(coalesce(x->'opportunities','[]')) y WHERE y->'deliveryProject'->>'id'=nxt->>'projectId') THEN RAISE EXCEPTION 'Invalid project reference' USING ERRCODE='42501';END IF;
    IF coalesce(nxt->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') x WHERE x->>'id'=nxt->>'customerId') THEN RAISE EXCEPTION 'Invalid customer reference'; END IF;
  END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'activities') a WHERE coalesce(a->>'customerId','')<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(nextp->'customers') c WHERE c->>'id'=a->>'customerId')) THEN RAISE EXCEPTION 'Invalid customer reference'; END IF;
 IF nextp=oldp THEN RETURN w.revision; END IF;
 new_revision:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,orbit_core_adapter.canonical_workspace_payload(p_subsidiary,nextp));
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'shared_ui_write',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',new_revision));
 RETURN new_revision;
END $function$;

CREATE OR REPLACE FUNCTION orbit_activity_internal.capture_universal(sid uuid, p_old jsonb, p_new jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a jsonb; old_a jsonb; s text; ev jsonb; old_stage text; new_stage text; person text; key text; eid uuid;
begin
 if p_new->'activities' is not distinct from p_old->'activities' then return; end if;
 select 'm'||member_slot into s FROM (SELECT m.email,m.member_slot,i.display_name,m.active AS is_active FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=sid) canonical_member where email=lower(auth.jwt()->>'email') and is_active;
 for a,old_a in
  select n.v,o.v from jsonb_array_elements(case when jsonb_typeof(p_new->'activities')='array' then p_new->'activities' else '[]'::jsonb end) n(v)
  left join jsonb_array_elements(case when jsonb_typeof(p_old->'activities')='array' then p_old->'activities' else '[]'::jsonb end) o(v)
  on o.v->>'id'=n.v->>'id' where n.v is distinct from o.v and coalesce(n.v->>'id','')<>''
 loop
  if old_a is null then
   perform orbit_activity_internal.emit_scoped(sid,a,'Activity created',s,case when coalesce(a->>'ownerId','')<>'' then 'Assigned to '||coalesce((select display_name FROM (SELECT m.email,m.member_slot,i.display_name,m.active AS is_active FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=sid) canonical_member where 'm'||member_slot=a->>'ownerId'),a->>'ownerId') else '' end,false,'created');
   continue;
  end if;
  if (a->>'ownerId',a->>'coLeadId') is distinct from (old_a->>'ownerId',old_a->>'coLeadId') then
   select coalesce(string_agg(coalesce(nullif(display_name,''),'Member '||member_slot),', ' order by member_slot),'Not assigned') into person FROM (SELECT m.email,m.member_slot,i.display_name,m.active AS is_active FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=sid) canonical_member where 'm'||member_slot in (a->>'ownerId',a->>'coLeadId');
   perform orbit_activity_internal.emit_scoped(sid,a,'Assignment changed',s,person,false);
  end if;
  if a->>'date' is distinct from old_a->>'date' then
   perform orbit_activity_internal.emit_scoped(sid,a,'Deadline changed',s,coalesce(old_a->>'date','—')||' → '||coalesce(a->>'date','—'),true);
  end if;
  old_stage:=coalesce(nullif(old_a->>'stage',''),old_a->>'status','');
  new_stage:=coalesce(nullif(a->>'stage',''),a->>'status','');
  if old_stage is distinct from new_stage then
   if new_stage='In progress' and old_stage not in ('Done','Review') then perform orbit_activity_internal.emit_scoped(sid,a,'Work started',s,'',false);
   elsif old_stage in ('Done','Review') and new_stage in ('To do','Planned','In progress','Backlog') then
    IF old_stage='Done' THEN
      ev:=a->'reopenHistory'->(jsonb_array_length(a->'reopenHistory')-1);
      eid:=orbit_activity_internal.emit_scoped(sid,a,'Returned for further work',s,coalesce(ev->>'reason',old_stage||' → '||new_stage),true,'reopen:'||(ev->>'id'));
      IF eid IS NOT NULL THEN UPDATE orbit_activity_internal.events SET message_subject='Decision needed' WHERE id=eid; END IF;
    ELSE perform orbit_activity_internal.emit_scoped(sid,a,'Returned for further work',s,old_stage||' → '||new_stage,true); END IF;
   elsif new_stage='Done' and a->'completion' is distinct from old_a->'completion' and a->'completion'->>'id' is not null then null; -- completion signal already exists
   else perform orbit_activity_internal.emit_scoped(sid,a,'Status changed',s,old_stage||' → '||new_stage,new_stage='Done');
   end if;
  end if;
  if a->'completion' is distinct from old_a->'completion' and a->'completion'->>'id' is not null and a->'completion'->>'id' is distinct from old_a->'completion'->>'id' then
   ev:=a->'completion';
   perform orbit_activity_internal.emit_scoped(sid,a,'Completion submitted',s,coalesce(ev->>'note',''),false,'completion:'||(ev->>'id'));
  end if;
  IF a->'completion'->'closure' IS DISTINCT FROM old_a->'completion'->'closure' AND jsonb_typeof(a->'completion'->'closure')='object' THEN
   perform orbit_activity_internal.emit_scoped(sid,a,'Status changed',s,'Creator accepted and closed the submitted work.',true,'closure:'||(a->'completion'->>'id'));
  END IF;
  if a->'checklistHistory' is distinct from old_a->'checklistHistory' and jsonb_typeof(a->'checklistHistory')='array' then
   for ev in select v from jsonb_array_elements(a->'checklistHistory') v where not (case when jsonb_typeof(old_a->'checklistHistory')='array' then old_a->'checklistHistory' else '[]'::jsonb end @> jsonb_build_array(v))
   loop
    key:='checklist:'||coalesce(ev->>'item','')||':'||coalesce(ev->>'at','')||':'||coalesce(ev->>'done','');
    perform orbit_activity_internal.emit_scoped(sid,a,'Checklist updated',s,(case when ev->>'done'='true' then 'Completed: ' else 'Reopened: ' end)||coalesce(ev->>'text',''),false,key);
   end loop;
  end if;
 end loop;
 return;
end $function$;