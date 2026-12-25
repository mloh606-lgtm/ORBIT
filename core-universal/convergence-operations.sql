-- adapters/orbit-lease-people-binding.sql
ALTER TABLE orbit_tenant_internal.unified_edit_leases ADD COLUMN IF NOT EXISTS holder_people_id uuid;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_lease_people_identity() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $f$
BEGIN
SELECT i.people_id INTO STRICT NEW.holder_people_id FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=NEW.holder_uid AND (NEW.subsidiary_id IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=NEW.subsidiary_id AND m.email=i.email AND m.member_slot=NEW.holder_slot AND m.active));
IF NEW.holder_people_id IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
RETURN NEW;
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.bind_lease_people_identity() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS bind_lease_people_identity ON orbit_tenant_internal.unified_edit_leases;
CREATE TRIGGER bind_lease_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.unified_edit_leases FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_lease_people_identity();
UPDATE orbit_tenant_internal.unified_edit_leases SET holder_uid=holder_uid;
ALTER TABLE orbit_tenant_internal.unified_edit_leases ALTER COLUMN holder_people_id SET NOT NULL;

-- adapters/orbit-people-lease-lifecycle.sql
CREATE OR REPLACE VIEW orbit_tenant_internal.activity_lease_read AS SELECT subsidiary_id,activity_id,holder_uid,holder_slot,tab_token,expires_at,holder_people_id FROM orbit_tenant_internal.unified_edit_leases WHERE subsidiary_id IS NOT NULL;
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
 ELSIF p_action='reopen' AND creator AND (a->>'status'='Done' OR a->>'stage'='Done') THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid reopen fields' USING ERRCODE='22023';END IF;
 a:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.reopen_completed_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,a),actor.people_id,clock_timestamp(),gen_random_uuid(),CASE WHEN orbit_tenant_internal.has_historical_completion(p_subsidiary,a) THEN 'historical:'||p_subsidiary::text||':'||p_activity END));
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
END $function$
;

-- adapters/orbit-people-lease-mutation.sql
CREATE OR REPLACE FUNCTION orbit_tenant_internal.mutate_edit_lease(p_subsidiary uuid,p_activity text,p_uid uuid,p_slot smallint,p_token uuid,p_action text)
RETURNS SETOF orbit_tenant_internal.unified_edit_leases LANGUAGE plpgsql SET search_path TO '' AS $f$
DECLARE k text:=coalesce(p_subsidiary::text,'legacy'); pid uuid;
BEGIN
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=p_uid AND (p_subsidiary IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.email=i.email AND m.active AND m.member_slot=p_slot));
IF pid IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
IF p_action='acquire' THEN
RETURN QUERY INSERT INTO orbit_tenant_internal.unified_edit_leases AS l(scope_key,subsidiary_id,activity_id,holder_uid,holder_slot,tab_token,expires_at,holder_people_id)
VALUES(k,p_subsidiary,p_activity,p_uid,p_slot,p_token,clock_timestamp()+interval '90 seconds',pid)
ON CONFLICT(scope_key,activity_id) DO UPDATE SET holder_uid=excluded.holder_uid,holder_slot=excluded.holder_slot,holder_people_id=excluded.holder_people_id,tab_token=excluded.tab_token,expires_at=excluded.expires_at
WHERE l.expires_at<=clock_timestamp() OR (l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid) RETURNING l.*;
ELSIF p_action='renew' THEN
RETURN QUERY UPDATE orbit_tenant_internal.unified_edit_leases l SET expires_at=clock_timestamp()+interval '90 seconds' WHERE l.scope_key=k AND l.activity_id=p_activity AND l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid AND l.expires_at>clock_timestamp() RETURNING l.*;
ELSE RAISE EXCEPTION 'Invalid internal lease mutation'; END IF;
END $f$;
-- adapters/orbit-people-lease-inspection.sql
CREATE OR REPLACE FUNCTION orbit_tenant_internal.activity_lease(p_subsidiary uuid, p_activity text, p_token uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; l record; mid text; acquired boolean:=false;
BEGIN
 IF p_activity IS NULL OR length(p_activity) NOT BETWEEN 1 AND 200 OR p_token IS NULL OR p_action IS NULL OR p_action NOT IN ('acquire','renew','release','inspect') THEN RAISE EXCEPTION 'Invalid lease request' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_people_actor(p_subsidiary);
 IF p_action='inspect' THEN
 SELECT r.revision,orbit_tenant_internal.assemble_operational_payload_raw(r.subsidiary_id) AS payload INTO w FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=p_subsidiary AND EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary);
 ELSE
 SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:=orbit_core_adapter.member_slot(p_subsidiary,actor.people_id::text);
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_action='release' THEN
 PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,p_activity,auth.uid(),p_token);
 RETURN jsonb_build_object('released',FOUND);END IF;
 SELECT x INTO a FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity;
 IF a IS NULL THEN RETURN jsonb_build_object('missing',true,'acquired',false,'locked',false); END IF;
 IF (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF p_action<>'inspect' AND (actor.persona='member' OR EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy')) AND mid IS DISTINCT FROM a->>'createdBy' AND mid IS DISTINCT FROM a->>'ownerId' AND mid IS DISTINCT FROM a->>'coLeadId' AND (mid IS DISTINCT FROM a->>'assignedBy' OR EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy')) THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 IF p_action='inspect' THEN
 SELECT * INTO l FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND expires_at>clock_timestamp();
 RETURN jsonb_build_object('acquired',coalesce(l.holder_uid=auth.uid() AND l.holder_people_id=actor.people_id AND l.tab_token=p_token,false),'locked',l.activity_id IS NOT NULL,'revision',w.revision,'activity',a,'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND i.people_id=l.holder_people_id AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END,'expires_at',l.expires_at,'lease_seconds',CASE WHEN l.activity_id IS NOT NULL THEN greatest(0,floor(extract(epoch FROM (l.expires_at-clock_timestamp())))) ELSE 0 END);
 END IF;
 IF p_action='acquire' THEN
 SELECT * INTO l FROM orbit_tenant_internal.mutate_edit_lease(p_subsidiary,p_activity,auth.uid(),substring(mid from 2)::smallint,p_token,'acquire');
 ELSE
 SELECT * INTO l FROM orbit_tenant_internal.mutate_edit_lease(p_subsidiary,p_activity,auth.uid(),substring(mid from 2)::smallint,p_token,'renew');
 END IF;
 acquired:=FOUND;
 IF NOT acquired THEN SELECT * INTO l FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND expires_at>clock_timestamp();END IF;
 RETURN jsonb_build_object('acquired',acquired,'locked',l.activity_id IS NOT NULL,'revision',w.revision,'activity',a,
 'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND i.people_id=l.holder_people_id AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END,'expires_at',l.expires_at,'lease_seconds',CASE WHEN l.activity_id IS NOT NULL THEN greatest(0,floor(extract(epoch FROM (l.expires_at-clock_timestamp())))) ELSE 0 END);
END $function$
;

-- adapters/orbit-slotless-lease-storage.sql
ALTER TABLE orbit_tenant_internal.unified_edit_leases ALTER COLUMN holder_slot DROP NOT NULL;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_lease_people_identity() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $f$
BEGIN
SELECT i.people_id INTO STRICT NEW.holder_people_id FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=NEW.holder_uid AND (NEW.subsidiary_id IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=NEW.subsidiary_id AND m.email=i.email AND m.active AND m.persona<>'observer'));
IF NEW.holder_people_id IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
RETURN NEW;
END $f$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.mutate_edit_lease(p_subsidiary uuid,p_activity text,p_uid uuid,p_slot smallint,p_token uuid,p_action text)
RETURNS SETOF orbit_tenant_internal.unified_edit_leases LANGUAGE plpgsql SET search_path TO '' AS $f$
DECLARE k text:=coalesce(p_subsidiary::text,'legacy'); pid uuid;
BEGIN
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=p_uid AND (p_subsidiary IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.email=i.email AND m.active AND m.persona<>'observer'));
IF pid IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
IF p_action='acquire' THEN
RETURN QUERY INSERT INTO orbit_tenant_internal.unified_edit_leases AS l(scope_key,subsidiary_id,activity_id,holder_uid,holder_slot,tab_token,expires_at,holder_people_id)
VALUES(k,p_subsidiary,p_activity,p_uid,p_slot,p_token,clock_timestamp()+interval '90 seconds',pid)
ON CONFLICT(scope_key,activity_id) DO UPDATE SET holder_uid=excluded.holder_uid,holder_slot=excluded.holder_slot,holder_people_id=excluded.holder_people_id,tab_token=excluded.tab_token,expires_at=excluded.expires_at
WHERE l.expires_at<=clock_timestamp() OR (l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid) RETURNING l.*;
ELSIF p_action='renew' THEN
RETURN QUERY UPDATE orbit_tenant_internal.unified_edit_leases l SET expires_at=clock_timestamp()+interval '90 seconds' WHERE l.scope_key=k AND l.activity_id=p_activity AND l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid AND l.expires_at>clock_timestamp() RETURNING l.*;
ELSE RAISE EXCEPTION 'Invalid internal lease mutation'; END IF;
END $f$;
-- adapters/orbit-people-lease-write-guards.sql
CREATE OR REPLACE FUNCTION orbit_tenant_internal.register_command(p_subsidiary uuid, p_revision bigint, p_collection text, p_id text, p_token uuid, p_action text, p_fields jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; pos bigint; mid text; k text; l record; acquired boolean; n bigint; new_id text; title text; assignee text; date_value text; end_value text; body jsonb; elevated boolean;
BEGIN
 IF p_collection IS NULL OR p_collection NOT IN ('meetingAgenda','projects') OR p_action IS NULL OR p_action NOT IN ('create','acquire','renew','release','save','archive') OR p_fields IS NULL OR jsonb_typeof(p_fields)<>'object' THEN RAISE EXCEPTION 'Invalid register command' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;elevated:=actor.persona IN ('admin','lead','pm');
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_collection='meetingAgenda' AND actor.persona<>'admin' OR p_collection='projects' AND NOT elevated THEN RAISE EXCEPTION 'ORBIT_REGISTER_WRITE_DENIED' USING ERRCODE='42501';END IF;
 IF p_action<>'create' THEN
  IF p_id IS NULL OR p_id!~'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' OR p_token IS NULL THEN RAISE EXCEPTION 'Invalid record or token' USING ERRCODE='22023';END IF;
  k:=p_collection||':'||p_id;
  SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(coalesce(w.payload->p_collection,'[]')) WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=p_id;
  IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(coalesce(w.payload->p_collection,'[]')) x WHERE x->>'id'=p_id)<>1 THEN RAISE EXCEPTION 'ORBIT_REGISTER_NOT_FOUND' USING ERRCODE='42501';END IF;
  IF NOT elevated AND a->>'createdBy' IS DISTINCT FROM mid THEN RAISE EXCEPTION 'ORBIT_REGISTER_WRITE_DENIED' USING ERRCODE='42501';END IF;
  IF p_action='release' THEN
   PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,k,auth.uid(),p_token);
   RETURN jsonb_build_object('released',FOUND);
  END IF;
  IF a->>'status'='Archived' THEN RAISE EXCEPTION 'Archived record' USING ERRCODE='42501';END IF;
  IF p_action IN ('acquire','renew') THEN
   IF p_action='acquire' THEN
    SELECT * INTO l FROM orbit_tenant_internal.mutate_edit_lease(p_subsidiary,k,auth.uid(),actor.member_slot,p_token,'acquire');
   ELSE
    SELECT * INTO l FROM orbit_tenant_internal.mutate_edit_lease(p_subsidiary,k,auth.uid(),actor.member_slot,p_token,'renew');
   END IF;
   acquired:=FOUND;
   IF NOT acquired THEN SELECT * INTO l FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=p_subsidiary AND activity_id=k AND expires_at>clock_timestamp();END IF;
   RETURN jsonb_build_object('acquired',acquired,'revision',w.revision,'record',a,'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND i.people_id=l.holder_people_id AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END);
  END IF;
  IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read t WHERE t.subsidiary_id=p_subsidiary AND t.activity_id=k AND t.holder_uid=auth.uid() AND t.holder_people_id=(SELECT i.people_id FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=auth.uid()) AND t.tab_token=p_token AND t.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_REQUIRED' USING ERRCODE='42501';END IF;
 ELSE
  IF p_id IS NOT NULL OR p_token IS NOT NULL THEN RAISE EXCEPTION 'Invalid create' USING ERRCODE='22023';END IF;
 END IF;
 IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 IF p_action='archive' THEN
  IF p_fields<>'{}' THEN RAISE EXCEPTION 'Invalid archive fields' USING ERRCODE='22023';END IF;
  body:=a||jsonb_build_object('status','Archived','archivedBy',mid,'archivedAt',clock_timestamp());
 ELSE
  IF EXISTS(SELECT 1 FROM jsonb_each(p_fields) x WHERE jsonb_typeof(x.value)<>'string') THEN RAISE EXCEPTION 'Invalid field type' USING ERRCODE='22023';END IF;
  title:=btrim(p_fields->>'title');
  IF title IS NULL OR length(title) NOT BETWEEN 1 AND 250 OR length(coalesce(p_fields->>'notes',''))>4000 THEN RAISE EXCEPTION 'Invalid title or notes' USING ERRCODE='22023';END IF;
  IF p_collection='meetingAgenda' THEN
   IF p_fields-ARRAY['title','notes','date','decision','assignee','nextStep']<>'{}' OR length(coalesce(p_fields->>'decision',''))>4000 OR length(coalesce(p_fields->>'nextStep',''))>1000 THEN RAISE EXCEPTION 'Invalid agenda fields' USING ERRCODE='22023';END IF;
   date_value:=p_fields->>'date';assignee:=coalesce(p_fields->>'assignee','');
   IF date_value IS NULL OR date_value!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN RAISE EXCEPTION 'Invalid meeting date' USING ERRCODE='22023';END IF;
   body:=jsonb_build_object('title',title,'notes',coalesce(p_fields->>'notes',''),'date',date_value::date,'decision',coalesce(p_fields->>'decision',''),'assignee',assignee,'nextStep',coalesce(p_fields->>'nextStep',''),'status',CASE WHEN length(btrim(coalesce(p_fields->>'decision','')))>0 THEN 'Decided' ELSE 'Open' END);
  ELSIF p_collection='projects' THEN
   IF p_fields-ARRAY['title','notes','start','due','lead','status']<>'{}' OR coalesce(p_fields->>'status','') NOT IN ('Planned','In progress','Done') THEN RAISE EXCEPTION 'Invalid project fields' USING ERRCODE='22023';END IF;
   date_value:=p_fields->>'start';end_value:=p_fields->>'due';assignee:=p_fields->>'lead';
   IF date_value IS NULL OR end_value IS NULL OR date_value!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR end_value!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR date_value::date>end_value::date OR coalesce(assignee,'')='' THEN RAISE EXCEPTION 'Invalid project dates or lead' USING ERRCODE='22023';END IF;
   body:=jsonb_build_object('title',title,'scope',coalesce(p_fields->>'notes',''),'start',date_value::date,'due',end_value::date,'lead',assignee,'status',p_fields->>'status');
  ELSE
   IF p_fields-ARRAY['title','notes','url']<>'{}' OR coalesce(p_fields->>'url','')!~'^https://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?([/?#][^[:space:]]*)?$' OR length(p_fields->>'url')>2000 THEN RAISE EXCEPTION 'Only HTTPS document references are allowed' USING ERRCODE='22023';END IF;
   body:=jsonb_build_object('title',title,'notes',coalesce(p_fields->>'notes',''),'url',p_fields->>'url','status','Active');
  END IF;
  IF coalesce(assignee,'')<>'' AND (NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=assignee FOR SHARE OF m,i) OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=assignee)) THEN RAISE EXCEPTION 'ORBIT_ASSIGNMENT_DENIED' USING ERRCODE='42501';END IF;
 END IF;
 IF p_action='create' THEN
  new_id:=gen_random_uuid()::text;body:=body||jsonb_build_object('id',new_id,'createdBy',mid,'createdAt',clock_timestamp());
  w.payload:=jsonb_set(w.payload,ARRAY[p_collection],coalesce(w.payload->p_collection,'[]')||jsonb_build_array(body));
 ELSE
  new_id:=p_id;body:=a||body||jsonb_build_object('updatedBy',mid,'updatedAt',clock_timestamp());
  w.payload:=jsonb_set(w.payload,ARRAY[p_collection,(pos-1)::text],body,false);
 END IF;
 n:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,orbit_core_adapter.canonical_workspace_payload(p_subsidiary,w.payload));
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'register_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'collection',p_collection,'record_id',new_id,'revision',n));
 IF k IS NOT NULL THEN PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,k,auth.uid(),p_token);END IF;
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'record_id',new_id,'revision',n);
END $function$
;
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
      IF NOT owner OR NOT is_open OR ev IS NULL OR ev->>'by' IS DISTINCT FROM mid OR ev->>'to' IS DISTINCT FROM coalesce(nullif(prev->>'assignedBy',''),prev->>'createdBy') OR ev->'seen' IS DISTINCT FROM 'false' OR ev?'ackBy' OR coalesce(nxt->'completionHistory','[]')=coalesce(prev->'completionHistory','[]') OR coalesce(length(ev->>'note'),0)>500 THEN RAISE EXCEPTION 'Use accountable completion and notification' USING ERRCODE='42501'; END IF;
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
END $function$
;
-- adapters/orbit-people-lease-display-guards.sql
CREATE OR REPLACE FUNCTION orbit_edit_internal.guard_workspace_edit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); tok text:=current_setting('orbit.activity_edit_token',true); expected text:=nullif(current_setting('orbit.activity_edit_activity',true),''); conflict_name text;
BEGIN
 IF uid IS NULL OR new.id<>'main' OR new.payload->'activities' IS NOT DISTINCT FROM old.payload->'activities' THEN RETURN new; END IF;
 IF expected IS NOT NULL AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(old.payload->'activities') AS o(activity)
  LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(new.payload->'activities') AS x(activity) WHERE x.activity->>'id'=expected) n ON true
  WHERE o.activity->>'id'=expected AND orbit_edit_internal.protected_fields(o.activity) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.activity)
 ) AND NOT EXISTS(
  SELECT 1 FROM orbit_edit_internal.lease_read WHERE activity_id=expected AND holder_uid=uid AND tab_token::text=tok AND expires_at>clock_timestamp()
 ) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_EXPIRED: Reopen the activity before saving' USING ERRCODE='P0001'; END IF;
 SELECT coalesce((SELECT i.display_name FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id WHERE s.name='NexPipo' AND m.active AND i.auth_user_id=l.holder_uid LIMIT 1),'Another team member')
 INTO conflict_name
 FROM orbit_edit_internal.lease_read l
 LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(old.payload->'activities') AS x(activity) WHERE x.activity->>'id'=l.activity_id) o ON true
 LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(new.payload->'activities') AS x(activity) WHERE x.activity->>'id'=l.activity_id) n ON true
 WHERE l.expires_at>clock_timestamp() AND NOT (l.holder_uid=uid AND l.tab_token::text=coalesce(tok,''))
 AND orbit_edit_internal.protected_fields(o.activity) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.activity)
 LIMIT 1;
 IF FOUND THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: % is editing this activity',conflict_name USING ERRCODE='P0001'; END IF;
 RETURN new;
END;
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_lease(p_subsidiary uuid, p_activity text, p_token uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE c jsonb; r jsonb; l record;
BEGIN
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='legacy') THEN
  r:=orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,p_token,p_action);
  IF p_action='release' THEN RETURN jsonb_build_object('released',true); END IF;
  RETURN r;
 END IF;
 IF p_action='inspect' THEN
   c:=orbit_tenant_internal.shared_ui_context(p_subsidiary);
   IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(c->'payload'->'activities') x WHERE x->>'id'=p_activity) THEN RETURN jsonb_build_object('missing',true,'revision',c->'revision'); END IF;
   SELECT x.expires_at,x.holder_people_id,x.holder_uid INTO l FROM orbit_tenant_internal.activity_lease_read x WHERE x.subsidiary_id=p_subsidiary AND x.activity_id=p_activity AND x.expires_at>clock_timestamp();
   RETURN jsonb_build_object('locked',FOUND,'revision',c->'revision','editor',coalesce((SELECT i.display_name FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND i.people_id=l.holder_people_id AND i.auth_user_id=l.holder_uid),'Another team member'));
 END IF;
 r:=orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,p_token,p_action);
 RETURN r||jsonb_build_object('lease_seconds',90);
END $function$
;
-- adapters/orbit-retire-lease-holder-slot.sql
CREATE OR REPLACE VIEW orbit_tenant_internal.activity_lease_read AS SELECT subsidiary_id,activity_id,holder_uid,NULL::smallint AS holder_slot,tab_token,expires_at,holder_people_id FROM orbit_tenant_internal.unified_edit_leases WHERE subsidiary_id IS NOT NULL;
CREATE OR REPLACE VIEW orbit_edit_internal.lease_read AS SELECT activity_id,holder_uid,NULL::smallint AS holder_slot,tab_token,expires_at,holder_people_id FROM orbit_tenant_internal.unified_edit_leases WHERE subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.mutate_edit_lease(p_subsidiary uuid,p_activity text,p_uid uuid,p_slot smallint,p_token uuid,p_action text)
RETURNS SETOF orbit_tenant_internal.unified_edit_leases LANGUAGE plpgsql SET search_path TO '' AS $f$
DECLARE k text:=coalesce(p_subsidiary::text,'legacy'); pid uuid;
BEGIN
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=p_uid AND (p_subsidiary IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.email=i.email AND m.active AND m.persona<>'observer'));
IF pid IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
IF p_action='acquire' THEN
RETURN QUERY INSERT INTO orbit_tenant_internal.unified_edit_leases AS l(scope_key,subsidiary_id,activity_id,holder_uid,tab_token,expires_at,holder_people_id)
VALUES(k,p_subsidiary,p_activity,p_uid,p_token,clock_timestamp()+interval '90 seconds',pid)
ON CONFLICT(scope_key,activity_id) DO UPDATE SET holder_uid=excluded.holder_uid,holder_people_id=excluded.holder_people_id,tab_token=excluded.tab_token,expires_at=excluded.expires_at
WHERE l.expires_at<=clock_timestamp() OR (l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid) RETURNING l.*;
ELSIF p_action='renew' THEN
RETURN QUERY UPDATE orbit_tenant_internal.unified_edit_leases l SET expires_at=clock_timestamp()+interval '90 seconds' WHERE l.scope_key=k AND l.activity_id=p_activity AND l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid AND l.expires_at>clock_timestamp() RETURNING l.*;
ELSE RAISE EXCEPTION 'Invalid internal lease mutation'; END IF;
END $f$;
ALTER TABLE orbit_tenant_internal.unified_edit_leases DROP COLUMN holder_slot;
-- adapters/orbit-cookie-permanent-identity.sql
ALTER TABLE orbit_tenant_internal.cookie_ledger ADD COLUMN member_people_id uuid;
ALTER TABLE orbit_tenant_internal.cookie_state ADD COLUMN member_people_id uuid;
UPDATE orbit_tenant_internal.cookie_ledger l SET member_people_id=i.people_id FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=l.subsidiary_id AND 'm'||m.member_slot=l.member_id AND (m.created_at<=l.recorded_at OR (m.created_at IS NULL AND l.actor=i.auth_user_id AND EXISTS(SELECT 1 FROM orbit_tenant_internal.operational_records o WHERE o.subsidiary_id=l.subsidiary_id AND o.collection='activities' AND o.record_id=l.activity_id AND o.body->>'ownerId'=l.member_id AND o.body->>'createdBy'=l.member_id AND (o.body->>'createdAt')::timestamptz<=l.recorded_at)));
UPDATE orbit_tenant_internal.cookie_state l SET member_people_id=i.people_id FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=l.subsidiary_id AND 'm'||m.member_slot=l.member_id;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_cookie_people_identity() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$ DECLARE pid uuid; BEGIN
IF TG_OP='UPDATE' THEN IF NEW.subsidiary_id IS NOT DISTINCT FROM OLD.subsidiary_id AND NEW.member_id IS NOT DISTINCT FROM OLD.member_id AND OLD.member_people_id IS NOT NULL THEN NEW.member_people_id:=OLD.member_people_id; RETURN NEW; END IF; END IF;
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=NEW.subsidiary_id AND 'm'||m.member_slot=NEW.member_id;
IF pid IS NULL OR (NEW.member_people_id IS NOT NULL AND NEW.member_people_id<>pid) THEN RAISE EXCEPTION 'Cookie identity mismatch' USING ERRCODE='42501'; END IF; NEW.member_people_id:=pid; RETURN NEW; END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.bind_cookie_people_identity() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER bind_cookie_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.cookie_ledger FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_cookie_people_identity();
CREATE TRIGGER bind_cookie_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.cookie_state FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_cookie_people_identity();
ALTER TABLE orbit_tenant_internal.cookie_ledger ALTER COLUMN member_people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.cookie_state ALTER COLUMN member_people_id SET NOT NULL;
CREATE OR REPLACE VIEW orbit_tenant_internal.unified_cookie_ledger AS SELECT subsidiary_id,source_path,id,recorded_at,member_id,activity_id,title,event,delta_quarters,reason,actor,period_marker,member_people_id FROM orbit_tenant_internal.cookie_ledger;
CREATE OR REPLACE VIEW orbit_tenant_internal.unified_cookie_state AS SELECT subsidiary_id,source_path,activity_id,member_id,title,quarters,status,reasons,member_people_id FROM orbit_tenant_internal.cookie_state;
-- adapters/orbit-cookie-people-writer.sql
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
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor,member_people_id)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),aid,ttl,e.event,e.delta_quarters,e.reason,auth.uid(),e.member_id
 FROM orbit_core.cookie_reconciliation_events(old.activity_id IS NOT NULL,old.member_people_id,old.quarters,old.status,old.reasons,orbit_core_adapter.people_id(sid,own),units,st,reasons,opening,false) e ORDER BY e.event_order;
 insert into orbit_tenant_internal.cookie_state(subsidiary_id,activity_id,member_id,title,quarters,status,reasons,member_people_id) values(sid,aid,own,ttl,units,st,reasons,orbit_core_adapter.people_id(sid,own)) on conflict(subsidiary_id,activity_id) do update set member_id=excluded.member_id,member_people_id=excluded.member_people_id,title=excluded.title,quarters=excluded.quarters,status=excluded.status,reasons=excluded.reasons;
 end loop;
 for old in select * from orbit_tenant_internal.cookie_state where subsidiary_id=sid and not(activity_id=any(seen_ids)) loop
 insert into orbit_tenant_internal.cookie_ledger(subsidiary_id,member_id,activity_id,title,event,delta_quarters,reason,actor,member_people_id)
 SELECT sid,orbit_core_adapter.member_slot(sid,e.member_id::text),old.activity_id,old.title,e.event,e.delta_quarters,e.reason,auth.uid(),e.member_id
 FROM orbit_core.cookie_reconciliation_events(true,old.member_people_id,old.quarters,old.status,old.reasons,NULL,NULL,NULL,NULL,false,true) e ORDER BY e.event_order;delete from orbit_tenant_internal.cookie_state where subsidiary_id=sid and activity_id=old.activity_id;
 end loop;
end$function$
;

-- adapters/orbit-operational-people-binding.sql
ALTER TABLE orbit_activity_internal.events ALTER COLUMN actor_people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.document_uploads ADD COLUMN uploader_people_id uuid;
ALTER TABLE orbit_tenant_internal.intray_requests ADD COLUMN assigned_people_id uuid;
ALTER TABLE orbit_private.orbit_intray_retired_storage ADD COLUMN assigned_people_id uuid;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_operational_people_identity() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE pid uuid; sid uuid; sl smallint;
BEGIN
IF TG_TABLE_NAME='document_uploads' THEN
 IF TG_OP='UPDATE' THEN IF NEW.subsidiary_id=OLD.subsidiary_id AND NEW.uploader=OLD.uploader AND NEW.slot=OLD.slot AND OLD.uploader_people_id IS NOT NULL THEN NEW.uploader_people_id:=OLD.uploader_people_id; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE i.auth_user_id=NEW.uploader AND m.subsidiary_id=NEW.subsidiary_id AND m.member_slot=NEW.slot;
 IF pid IS NULL OR (NEW.uploader_people_id IS NOT NULL AND NEW.uploader_people_id<>pid) THEN RAISE EXCEPTION 'Uploader identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.uploader_people_id:=pid;
ELSE
 IF NEW.assigned_slot IS NULL THEN NEW.assigned_people_id:=NULL; RETURN NEW; END IF;
 IF TG_TABLE_SCHEMA='orbit_private' THEN sid:='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid; ELSE sid:=NEW.subsidiary_id; END IF;
 IF TG_OP='UPDATE' THEN IF NEW.assigned_slot IS NOT DISTINCT FROM OLD.assigned_slot AND OLD.assigned_people_id IS NOT NULL THEN NEW.assigned_people_id:=OLD.assigned_people_id; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE m.subsidiary_id=sid AND m.member_slot=NEW.assigned_slot;
 IF pid IS NULL THEN RAISE EXCEPTION 'Assignment identity missing' USING ERRCODE='42501'; END IF;
 IF TG_OP='INSERT' AND NEW.assigned_people_id IS NOT NULL AND NEW.assigned_people_id<>pid THEN RAISE EXCEPTION 'Assignment identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.assigned_people_id:=pid;
END IF; RETURN NEW; END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.bind_operational_people_identity() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER bind_operational_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.document_uploads FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_operational_people_identity();
CREATE TRIGGER bind_operational_people_identity BEFORE INSERT OR UPDATE ON orbit_tenant_internal.intray_requests FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_operational_people_identity();
CREATE TRIGGER bind_operational_people_identity BEFORE INSERT OR UPDATE ON orbit_private.orbit_intray_retired_storage FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.bind_operational_people_identity();
ALTER TABLE orbit_tenant_internal.document_uploads ALTER COLUMN uploader_people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.intray_requests ADD CONSTRAINT intray_people_assignment_parity CHECK ((assigned_slot IS NULL)=(assigned_people_id IS NULL));
ALTER TABLE orbit_private.orbit_intray_retired_storage ADD CONSTRAINT retired_intray_people_assignment_parity CHECK ((assigned_slot IS NULL)=(assigned_people_id IS NULL));

-- Permanent People ID contract for the shared workspace UI. Existing v2 callers remain unchanged until coordinated cutover.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_people_context(p_subsidiary uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $f$
DECLARE ctx jsonb; roster jsonb; pid uuid;
BEGIN
IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
ctx:=orbit_tenant_internal.shared_ui_context(p_subsidiary);
pid:=orbit_core_adapter.people_id(p_subsidiary,'m'||(ctx->>'member_slot'));
SELECT coalesce(jsonb_agg(r||jsonb_build_object('people_id',orbit_core_adapter.people_id(p_subsidiary,'m'||(r->>'member_slot'))) ORDER BY ord),'[]'::jsonb) INTO roster
FROM jsonb_array_elements(ctx->'roster') WITH ORDINALITY z(r,ord);
RETURN (ctx-'member_slot')||jsonb_build_object('people_id',pid,'roster',roster,'payload',orbit_core_adapter.canonical_workspace_payload(p_subsidiary,ctx->'payload'));
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_people_context(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_people_context(uuid) TO authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_people_write(p_subsidiary uuid,p_expected_revision bigint,p_payload jsonb,p_edit_activity text,p_edit_token uuid)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $f$
DECLARE legacy jsonb;
BEGIN
IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.persona<>'observer') THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR pg_column_size(p_payload)>3000000 THEN RAISE EXCEPTION 'Invalid workspace payload' USING ERRCODE='22023'; END IF;
legacy:=orbit_core_adapter.legacy_workspace_payload(p_subsidiary,p_payload);
IF orbit_core_adapter.canonical_workspace_payload(p_subsidiary,legacy) IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'ORBIT_CANONICAL_PAYLOAD_MISMATCH' USING ERRCODE='22023'; END IF;
RETURN orbit_tenant_internal.shared_ui_write(p_subsidiary,p_expected_revision,legacy,p_edit_activity,p_edit_token);
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_people_write(uuid,bigint,jsonb,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_people_write(uuid,bigint,jsonb,text,uuid) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_shared_ui_people_context_v3(p_subsidiary uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $f$ SELECT orbit_tenant_internal.shared_ui_people_context(p_subsidiary) $f$;
REVOKE ALL ON FUNCTION public.orbit_shared_ui_people_context_v3(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_shared_ui_people_context_v3(uuid) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_shared_ui_people_write_v3(p_subsidiary uuid,p_expected_revision bigint,p_payload jsonb,p_edit_activity text DEFAULT NULL,p_edit_token uuid DEFAULT NULL)
RETURNS bigint LANGUAGE sql SET search_path='' AS $f$ SELECT orbit_tenant_internal.shared_ui_people_write(p_subsidiary,p_expected_revision,p_payload,p_edit_activity,p_edit_token) $f$;
REVOKE ALL ON FUNCTION public.orbit_shared_ui_people_write_v3(uuid,bigint,jsonb,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_shared_ui_people_write_v3(uuid,bigint,jsonb,text,uuid) TO authenticated;


-- Shared register and In-tray People ID contracts; the existing command functions retain permission, revision and lease authority.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_intray(p_subsidiary uuid, p_action text, p_id uuid DEFAULT NULL::uuid, p_version bigint DEFAULT NULL::bigint, p_revision bigint DEFAULT NULL::bigint, p_fields jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record;actor record;w record;t orbit_tenant_internal.intray_requests%rowtype; mid text; lead text; co text; customer text;project text;start_on date;due_on date;title text;description text;notes text;act jsonb;newp jsonb;nextrev bigint;rows jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status IN ('active','legacy');
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id),'[]') INTO rows FROM (SELECT q.id,q.title,q.description,q.start_date,q.due_date,q.status,q.activity_id,q.created_at,q.updated_at,q.version,q.retirement_reason FROM orbit_tenant_internal.intray_requests q WHERE q.subsidiary_id=p_subsidiary AND q.attention_activity_id IS NULL ORDER BY q.created_at DESC,q.id LIMIT 1001) r;
  IF jsonb_array_length(rows)>1000 THEN RAISE EXCEPTION 'In-tray exceeds display limit; contact administrator';END IF;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'records',rows,'can_drop',orbit_tenant_internal.has_assigned_authority(p_subsidiary,'intray_submission'),'can_route',a.persona='admin');
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('drop','route','retire') OR p_id IS NULL OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid In-tray command' USING ERRCODE='22023';END IF;
 IF a.status='legacy' THEN
 SELECT x.role AS persona,x.member_slot,x.email INTO STRICT actor FROM (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m where m.subsidiary_id=p_subsidiary) x JOIN auth.users u ON u.id=auth.uid() AND lower(u.email)=x.email WHERE x.email=lower(auth.jwt()->>'email') AND x.is_active AND x.member_slot IS NOT NULL FOR SHARE OF x;
 ELSE
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 END IF;
 IF actor.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 -- Lock the same snapshot before request rows for every mutation, including executive drops.
 IF a.status='legacy' THEN
 SELECT payload,revision INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE;
 ELSE
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501';END IF;
 IF p_action='drop' THEN
  IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,'intray_submission') THEN RAISE EXCEPTION 'Assigned In-tray submission authority required' USING ERRCODE='42501';END IF;
  title:=btrim(p_fields->>'title');description:=coalesce(p_fields->>'description','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;
  IF title IS NULL OR length(title) NOT BETWEEN 1 AND 200 OR length(description)>10000 OR (start_on IS NOT NULL AND due_on IS NOT NULL AND start_on>due_on) THEN RAISE EXCEPTION 'Invalid request' USING ERRCODE='22023';END IF;
  INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,start_date,due_date,created_by) VALUES(p_subsidiary,p_id,title,description,start_on,due_on,auth.uid()) ON CONFLICT(subsidiary_id,id) DO NOTHING;
  SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
  IF t.attention_activity_id IS NOT NULL OR t.created_by IS DISTINCT FROM auth.uid() OR t.title IS DISTINCT FROM title OR t.description IS DISTINCT FROM description OR t.start_date IS DISTINCT FROM start_on OR t.due_date IS DISTINCT FROM due_on THEN RAISE EXCEPTION 'Request identifier already used' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501';END IF;
  IF p_version IS DISTINCT FROM t.version OR p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Request or workspace changed; reload' USING ERRCODE='40001';END IF;
  IF t.status<>'In-tray' THEN RAISE EXCEPTION 'Request already organised or retired' USING ERRCODE='22023';END IF;
  IF p_action='retire' THEN
   notes:=btrim(p_fields->>'reason');
   IF NOT orbit_tenant_internal.intray_retirement_reason_valid(notes) THEN RAISE EXCEPTION 'Retirement reason required (20–2000 characters)' USING ERRCODE='22023';END IF;
   IF a.status='legacy' THEN
    PERFORM public.orbit_retire_request(p_id,w.revision,t.updated_at,notes,'RETIRE REQUEST');
    SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
   ELSE
   UPDATE orbit_tenant_internal.intray_requests SET status='Retired',retirement_reason=notes,retired_by=auth.uid(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
   END IF;
  ELSE
   lead:=p_fields->>'lead';co:=coalesce(p_fields->>'co_lead','');customer:=coalesce(p_fields->>'customer','');project:=coalesce(p_fields->>'project','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;notes:=coalesce(p_fields->>'notes','');
   IF lead IS NULL OR lead=co OR NOT orbit_tenant_internal.intray_route_dates_valid(start_on,due_on) OR length(notes)>10000 THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
   IF a.status='legacy' THEN
    IF NOT EXISTS(SELECT 1 FROM (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m where m.subsidiary_id=p_subsidiary) m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=lead FOR SHARE OF m) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m where m.subsidiary_id=p_subsidiary) m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=co FOR SHARE OF m)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   ELSE
   IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=lead FOR SHARE OF m,i) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=co FOR SHARE OF m,i)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   END IF;
   IF customer<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'customers') x WHERE x->>'id'=customer) THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501';END IF;
   
   PERFORM orbit_tenant_internal.resolve_routing_project(w.payload,project,customer);
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x WHERE orbit_tenant_internal.intray_compat_link_matches(x,p_id)) THEN RAISE EXCEPTION 'Request already linked; review existing activity' USING ERRCODE='40001';END IF;
   act:=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'createdBy',mid,'assignedBy',mid,'ownerId',lead,'coLeadId',co,'type','To-do','date',due_on::text,'startDate',start_on::text,'time','','status','Planned','stage','To do','priority','Normal','notes',concat_ws(chr(10),nullif(t.description,''),nullif(notes,'')),'customerId',customer,'projectId',project,'createdAt',now(),'storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','checklist','[]'::jsonb);
   newp:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(act));
   IF pg_column_size(newp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
   IF a.status='legacy' THEN
     nextrev:=public.orbit_write_workspace(w.revision,newp);
   ELSE
     nextrev:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,orbit_core_adapter.canonical_workspace_payload(p_subsidiary,newp));
   END IF;
   UPDATE orbit_tenant_internal.intray_requests SET status='Organised',activity_id=act->>'id',assigned_slot=substring(lead from 2)::smallint,category='General work',organised_at=now(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  END IF;
 END IF;
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'intray_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'version',t.version));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'activity_id',t.activity_id,'version',t.version,'revision',coalesce(nextrev,w.revision));
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.people_register_command(p_subsidiary uuid,p_revision bigint,p_collection text,p_id text,p_token uuid,p_action text,p_fields jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $f$
DECLARE fields text[]; legacy jsonb; result jsonb;
BEGIN
IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.persona<>'observer') THEN RAISE EXCEPTION 'ORBIT_REGISTER_WRITE_DENIED' USING ERRCODE='42501'; END IF;
IF p_collection NOT IN ('meetingAgenda','projects') OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid register command' USING ERRCODE='22023'; END IF;
fields:=CASE p_collection WHEN 'meetingAgenda' THEN ARRAY['assignee'] ELSE ARRAY['lead'] END;
legacy:=orbit_core_adapter.map_legacy_event(p_subsidiary,p_fields,fields);
result:=orbit_tenant_internal.register_command(p_subsidiary,p_revision,p_collection,p_id,p_token,p_action,legacy);
IF jsonb_typeof(result->'record')='object' THEN
  result:=jsonb_set(result,'{record}',orbit_core_adapter.map_event(p_subsidiary,result->'record',fields||ARRAY['createdBy','updatedBy','archivedBy']));
END IF;
RETURN result;
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.people_register_command(uuid,bigint,text,text,uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.people_register_command(uuid,bigint,text,text,uuid,text,jsonb) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_subsidiary_people_register_v2(p_subsidiary uuid,p_revision bigint,p_collection text,p_id text,p_token uuid,p_action text,p_fields jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE sql SET search_path='' AS $f$ SELECT orbit_tenant_internal.people_register_command(p_subsidiary,p_revision,p_collection,p_id,p_token,p_action,p_fields) $f$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_people_register_v2(uuid,bigint,text,text,uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_people_register_v2(uuid,bigint,text,text,uuid,text,jsonb) TO authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_people_intray(p_subsidiary uuid,p_action text,p_id uuid,p_version bigint,p_revision bigint,p_fields jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $f$
DECLARE legacy jsonb:=p_fields; result jsonb; records jsonb;
BEGIN
IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND (p_action='list' OR x.persona='admin')) THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
IF jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid In-tray command' USING ERRCODE='22023'; END IF;
IF p_action='route' THEN legacy:=orbit_core_adapter.map_legacy_event(p_subsidiary,p_fields,ARRAY['lead','co_lead']); END IF;
result:=orbit_tenant_internal.scoped_intray(p_subsidiary,p_action,p_id,p_version,p_revision,legacy);
IF p_action='list' THEN
SELECT coalesce(jsonb_agg(r||jsonb_build_object('assigned_people_id',q.assigned_people_id) ORDER BY ord),'[]'::jsonb) INTO records
FROM jsonb_array_elements(result->'records') WITH ORDINALITY z(r,ord)
JOIN orbit_tenant_internal.intray_requests q ON q.subsidiary_id=p_subsidiary AND q.id=(r->>'id')::uuid;
IF jsonb_array_length(records)<>jsonb_array_length(result->'records') THEN RAISE EXCEPTION 'In-tray read mismatch' USING ERRCODE='40001'; END IF;
result:=jsonb_set(result,'{records}',records);
END IF;
RETURN result;
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.scoped_people_intray(uuid,text,uuid,bigint,bigint,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.scoped_people_intray(uuid,text,uuid,bigint,bigint,jsonb) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_scoped_people_intray_v5(p_subsidiary uuid,p_action text,p_id uuid DEFAULT NULL,p_version bigint DEFAULT NULL,p_revision bigint DEFAULT NULL,p_fields jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE sql SET search_path='' AS $f$ SELECT orbit_tenant_internal.scoped_people_intray(p_subsidiary,p_action,p_id,p_version,p_revision,p_fields) $f$;
REVOKE ALL ON FUNCTION public.orbit_scoped_people_intray_v5(uuid,text,uuid,bigint,bigint,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_scoped_people_intray_v5(uuid,text,uuid,bigint,bigint,jsonb) TO authenticated;


-- FOREWARD keeps its executive authorization and lifecycle writer authority; read projections use permanent People IDs.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.foreward_people_dashboard(p_subsidiary uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $f$
DECLARE result jsonb; tray jsonb;
BEGIN
IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_EXECUTIVE_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
result:=public.foreward_subsidiary_dashboard_v1(p_subsidiary);
SELECT coalesce(jsonb_agg((t-'assigned_slot')||jsonb_build_object('assigned_people_id',CASE WHEN t->>'assigned_slot' IS NULL THEN NULL ELSE orbit_core_adapter.people_id(p_subsidiary,'m'||(t->>'assigned_slot')) END) ORDER BY ord),'[]'::jsonb) INTO tray FROM jsonb_array_elements(result->'tray') WITH ORDINALITY z(t,ord);
RETURN result||jsonb_build_object('payload',orbit_core_adapter.canonical_workspace_payload(p_subsidiary,result->'payload'),'tray',tray);
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.foreward_people_dashboard(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.foreward_people_dashboard(uuid) TO authenticated;
CREATE OR REPLACE FUNCTION public.foreward_people_dashboard_v2(p_subsidiary uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $f$ SELECT orbit_tenant_internal.foreward_people_dashboard(p_subsidiary) $f$;
REVOKE ALL ON FUNCTION public.foreward_people_dashboard_v2(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.foreward_people_dashboard_v2(uuid) TO authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.foreward_people_lifecycle(p_subsidiary uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $f$
DECLARE result jsonb; commitments jsonb; outcomes jsonb;
BEGIN
IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_EXECUTIVE_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
result:=public.foreward_direction_lifecycle_v1(p_subsidiary);
SELECT coalesce(jsonb_agg((t-'lead_slot')||jsonb_build_object('lead_people_id',CASE WHEN t->>'lead_slot' IS NULL THEN NULL ELSE orbit_core_adapter.people_id(p_subsidiary,'m'||(t->>'lead_slot')) END) ORDER BY ord),'[]'::jsonb) INTO commitments FROM jsonb_array_elements(result->'commitments') WITH ORDINALITY z(t,ord);
SELECT coalesce(jsonb_agg((t-'lead_slot')||jsonb_build_object('lead_people_id',CASE WHEN t->>'lead_slot' IS NULL THEN NULL ELSE orbit_core_adapter.people_id(p_subsidiary,'m'||(t->>'lead_slot')) END) ORDER BY ord),'[]'::jsonb) INTO outcomes FROM jsonb_array_elements(result->'outcomes') WITH ORDINALITY z(t,ord);
RETURN result||jsonb_build_object('commitments',commitments,'outcomes',outcomes);
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.foreward_people_lifecycle(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.foreward_people_lifecycle(uuid) TO authenticated;
CREATE OR REPLACE FUNCTION public.foreward_people_lifecycle_v2(p_subsidiary uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $f$ SELECT orbit_tenant_internal.foreward_people_lifecycle(p_subsidiary) $f$;
REVOKE ALL ON FUNCTION public.foreward_people_lifecycle_v2(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.foreward_people_lifecycle_v2(uuid) TO authenticated;


-- Historical NexPipo reconciliation reads retain the existing row-level privileges.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary uuid,p_slot smallint)
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $f$
BEGIN
IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='legacy') THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
IF p_slot IS NULL THEN RETURN NULL; END IF;
RETURN orbit_core_adapter.people_id(p_subsidiary,'m'||p_slot);
END $f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.legacy_scoped_people_id(uuid,smallint) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.legacy_scoped_people_id(uuid,smallint) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_legacy_people_records_v2(p_subsidiary uuid,p_register text,p_offset integer DEFAULT 0,p_limit integer DEFAULT 500)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $f$
DECLARE result jsonb;
BEGIN
PERFORM orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,NULL);
IF p_offset IS NULL OR p_offset<0 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
CASE p_register
WHEN 'tray' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'assigned_slot')||jsonb_build_object('assigned_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.assigned_slot)) ORDER BY t.id),'[]') INTO result
 FROM (SELECT id,title,status,assigned_slot,updated_at,retired_at,retirement_reason FROM public.orbit_intray ORDER BY id OFFSET p_offset LIMIT p_limit) t;
WHEN 'commitments' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'lead_slot')||jsonb_build_object('lead_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.lead_slot)) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_commitments WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'outcomes' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'lead_slot')||jsonb_build_object('lead_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.lead_slot)) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_outcomes WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'credits' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'beneficiary_slot')||jsonb_build_object('beneficiary_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.beneficiary_slot)) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT request_id,outcome_version,beneficiary_slot,period_start,period_end FROM public.orbit_harvest_credits ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
ELSE RAISE EXCEPTION 'Unknown register' USING ERRCODE='22023';
END CASE;
RETURN result;
END $f$;
REVOKE ALL ON FUNCTION public.orbit_legacy_people_records_v2(uuid,text,integer,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_legacy_people_records_v2(uuid,text,integer,integer) TO authenticated;

-- Physically retire empty, disconnected numbered-slot storage. Fail closed if historical data appears.
DO $retire_empty_slots$
BEGIN
  LOCK TABLE public.orbit_decisions, public.orbit_milestones, public.orbit_risks, orbit_private.orbit_intray_retired_storage IN ACCESS EXCLUSIVE MODE;
  IF EXISTS (SELECT 1 FROM public.orbit_decisions) OR EXISTS (SELECT 1 FROM public.orbit_milestones) OR EXISTS (SELECT 1 FROM public.orbit_risks) OR EXISTS (SELECT 1 FROM orbit_private.orbit_intray_retired_storage) THEN
    RAISE EXCEPTION 'Legacy slot retirement blocked: historical rows require reconciliation';
  END IF;
END $retire_empty_slots$;
ALTER TABLE public.orbit_decisions DROP COLUMN owner_slot;
ALTER TABLE public.orbit_milestones DROP COLUMN owner_slot;
ALTER TABLE public.orbit_risks DROP COLUMN owner_slot;
DROP TRIGGER bind_operational_people_identity ON orbit_private.orbit_intray_retired_storage;
ALTER TABLE orbit_private.orbit_intray_retired_storage DROP COLUMN assigned_slot;

-- Retire physical event actor slots after preserving historical People attribution.
LOCK TABLE orbit_activity_internal.events IN ACCESS EXCLUSIVE MODE;
DO $event_check$ BEGIN
 IF EXISTS (SELECT 1 FROM orbit_activity_internal.events e WHERE e.actor_slot ~ '^m[0-9]+$' AND (e.actor_people_id IS NULL OR NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=e.subsidiary_id AND 'm'||m.member_slot=e.actor_slot AND i.people_id=e.actor_people_id))) THEN RAISE EXCEPTION 'Event actor People mapping unresolved'; END IF;
END $event_check$;
CREATE OR REPLACE FUNCTION public.orbit_activity_feed_v1(p_subsidiary uuid, p_activity text DEFAULT NULL::text, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE actor record; payload jsonb; slot text; result jsonb;
BEGIN
SELECT m.email,m.member_slot INTO actor FROM orbit_tenant_internal.authorized_workspaces() w JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=w.subsidiary_id JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE w.subsidiary_id=p_subsidiary AND w.persona<>'observer' AND m.active AND m.member_slot IS NOT NULL AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email');
IF NOT FOUND THEN RAISE EXCEPTION 'Activity access denied' USING ERRCODE='42501'; END IF;
slot:='m'||actor.member_slot;
payload:=orbit_tenant_internal.assemble_operational_payload(p_subsidiary);
IF p_activity IS NOT NULL AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'activities') v WHERE v->>'id'=p_activity AND orbit_activity_internal.participant(v,slot)) THEN RAISE EXCEPTION 'Activity access denied' USING ERRCODE='42501'; END IF;
SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.created_at DESC,q.id DESC),'[]'::jsonb) INTO result FROM (
SELECT e.id,e.activity_id,e.kind,e.actor_name,e.body,e.created_at,e.source_key,e.message_subject,e.reply_to_event_id,e.actor_people_id,(r.event_id IS NOT NULL AND r.acknowledged_at IS NULL) unread,(SELECT coalesce(jsonb_agg(jsonb_build_object('name',rr.recipient_name,'people_id',rr.recipient_people_id,'acknowledged_at',rr.acknowledged_at) ORDER BY rr.recipient_name),'[]'::jsonb) FROM orbit_activity_internal.receipts rr WHERE rr.event_id=e.id) receipts
FROM orbit_activity_internal.events e LEFT JOIN orbit_activity_internal.receipts r ON r.event_id=e.id AND r.recipient_email=actor.email
WHERE e.subsidiary_id=p_subsidiary AND ((p_activity IS NOT NULL AND e.activity_id=p_activity) OR (p_activity IS NULL AND r.event_id IS NOT NULL AND r.acknowledged_at IS NULL AND EXISTS(SELECT 1 FROM jsonb_array_elements(payload->'activities') v WHERE v->>'id'=e.activity_id AND orbit_activity_internal.participant(v,slot))))
ORDER BY e.created_at DESC,e.id DESC LIMIT (CASE WHEN p_activity IS NULL THEN NULL ELSE 100 END) OFFSET (CASE WHEN p_activity IS NULL THEN 0 ELSE greatest(coalesce(p_offset,0),0) END)) q;
RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_activity_update_v1(p_subsidiary uuid, p_activity text, p_kind text, p_body text, p_request uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
declare actor record; a jsonb; slot text; existing orbit_activity_internal.events; payload jsonb; eid uuid;
begin
if not exists(select 1 from orbit_tenant_internal.authorized_workspaces() w where w.subsidiary_id=p_subsidiary and w.persona<>'observer') then raise exception 'Activity access denied' using errcode='42501'; end if;
select * into strict actor from orbit_tenant_internal.universal_activity_actor(p_subsidiary);
slot:='m'||actor.member_slot;
if p_request is null or p_kind is null or p_kind not in ('Progress update','Issue','Clarification','Reply') or length(btrim(coalesce(p_body,''))) not between 1 and 2000 then raise exception 'Enter an update (1–2000 characters)'; end if;
select w.payload into strict payload from orbit_tenant_internal.lock_activity_workspace(p_subsidiary) w;
select v into a from jsonb_array_elements(payload->'activities') v where v->>'id'=p_activity;
if a is null or not orbit_activity_internal.participant(a,slot) then raise exception 'Activity access denied' using errcode='42501'; end if;
select * into existing from orbit_activity_internal.events where id=p_request;
if existing.id is not null then
if existing.subsidiary_id=p_subsidiary and existing.activity_id=p_activity and existing.kind=p_kind and existing.body=btrim(p_body) and existing.actor_people_id=(select i.people_id from orbit_tenant_internal.identities i where i.email=actor.email) then return p_request; end if;
raise exception 'Update identifier already used'; end if;
if lower(coalesce(a->>'status','')) in ('cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('cancelled','canceled','archived') then raise exception 'Activity is cancelled or archived'; end if;
eid:=orbit_activity_internal.emit_universal(p_subsidiary,a,p_kind,slot,btrim(p_body),true,null,now(),p_request);
if eid is null then raise exception 'Update identifier already used'; end if;
perform orbit_tenant_internal.record_subsidiary_audit(actor.email,'shared_activity_update',jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'event_id',p_request));
return eid;
end $function$
;
CREATE OR REPLACE FUNCTION orbit_activity_internal.emit_universal(sid uuid, a jsonb, k text, s text, b text, notify boolean, sk text, event_time timestamp with time zone, event_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare eid uuid; actor text; pid uuid;
begin
select coalesce(nullif(i.display_name,''),'Member '||m.member_slot),i.people_id into actor,pid from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=sid and 'm'||m.member_slot=s;
if s ~ '^m[0-9]+$' and pid is null then raise exception 'Operational event People identity missing' using errcode='42501'; end if;
insert into orbit_activity_internal.events(id,subsidiary_id,activity_id,kind,actor_name,actor_people_id,body,created_at,source_key) values(event_id,sid,a->>'id',k,coalesce(actor,'System'),pid,left(coalesce(b,''),2000),event_time,sk) on conflict do nothing returning id into eid;
if eid is not null and notify then
insert into orbit_activity_internal.receipts(event_id,recipient_email,recipient_name,recipient_people_id) select eid,m.email,coalesce(nullif(i.display_name,''),'Member '||m.member_slot),i.people_id from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=sid and m.active and 'm'||m.member_slot is distinct from s and (case when s=a->>'createdBy' then 'm'||m.member_slot in (a->>'ownerId',a->>'coLeadId') else 'm'||m.member_slot=a->>'createdBy' end);
end if;
return eid;
end $function$
;
CREATE OR REPLACE FUNCTION orbit_activity_internal.memory_actor_guard_v1()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE pid uuid;
BEGIN
IF new.kind NOT IN ('Activity created','Checklist updated','Completion submitted','Progress update') THEN RETURN new; END IF;
IF new.actor_people_id IS NULL THEN
 IF new.actor_name='System' THEN RETURN new; END IF;
 RAISE EXCEPTION 'Operational event People identity missing' USING ERRCODE='42501';
END IF;
SELECT i.people_id INTO pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
WHERE m.subsidiary_id=new.subsidiary_id AND i.people_id=new.actor_people_id AND (m.created_at<=new.created_at OR (m.created_at IS NULL AND m.active AND m.persona<>'observer' AND i.auth_user_id=auth.uid() AND lower(i.email)=lower(auth.jwt()->>'email') AND new.actor_people_id=i.people_id AND new.created_at>=transaction_timestamp() AND new.created_at<=clock_timestamp()));
IF pid IS NULL OR new.actor_people_id<>pid THEN RAISE EXCEPTION 'Operational event People identity mismatch' USING ERRCODE='42501'; END IF;
new.actor_people_id:=pid; RETURN new;
END $function$
;
ALTER TABLE orbit_activity_internal.events DROP COLUMN actor_slot;

-- Retire physical document upload slot while retaining authenticated account and People attribution.
LOCK TABLE orbit_tenant_internal.document_uploads IN ACCESS EXCLUSIVE MODE;
DO $document_identity_check$ BEGIN
IF EXISTS (SELECT 1 FROM orbit_tenant_internal.document_uploads u WHERE u.uploader_people_id IS NULL OR NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE i.people_id=u.uploader_people_id AND m.subsidiary_id=u.subsidiary_id AND m.member_slot=u.slot)) THEN RAISE EXCEPTION 'Document uploader People mapping unresolved'; END IF;
END $document_identity_check$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.document_object_allowed(p_path text, p_write boolean)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND EXISTS(
 SELECT 1 FROM orbit_tenant_internal.document_uploads u
 JOIN orbit_tenant_internal.subsidiaries s ON s.id=u.subsidiary_id AND (s.status='active' OR (s.status='legacy' AND s.name='NexPipo'))
 JOIN orbit_tenant_internal.record_sets rs ON rs.subsidiary_id=s.id
 JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id AND m.active
 JOIN orbit_tenant_internal.identities i ON i.email=m.email AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email')
 WHERE u.object_path=p_path AND
 CASE WHEN p_write THEN u.finalized_at IS NULL AND u.expires_at>statement_timestamp() AND u.uploader=auth.uid() AND u.uploader_people_id=i.people_id AND m.persona IN ('admin','lead','pm','member')
 ELSE u.finalized_at IS NOT NULL AND EXISTS(SELECT 1 FROM orbit_tenant_internal.operational_records r CROSS JOIN LATERAL jsonb_array_elements(coalesce(r.body->'versions','[]')) v WHERE r.subsidiary_id=s.id AND r.collection='privateDocuments' AND r.record_id=u.document_id::text AND v->>'objectPath'=u.object_path AND (coalesce(r.body->>'visibility','Team')='Team' OR r.body->>'ownerUid'=auth.uid()::text))
 END)
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.document_command(p_subsidiary uuid, p_revision bigint, p_action text, p_document uuid, p_upload uuid, p_title text, p_filename text, p_size bigint, p_notes text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; actor_people_id uuid; w record; d jsonb; pos bigint; mid text; u orbit_tenant_internal.document_uploads%ROWTYPE; existing_count int; vid uuid; did uuid; path text; v jsonb; n bigint;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
 SELECT revision,payload INTO w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 SELECT i.people_id INTO STRICT actor_people_id FROM orbit_tenant_internal.identities i WHERE i.email=actor.email AND i.auth_user_id=auth.uid();
 IF actor_people_id IS NULL THEN RAISE EXCEPTION 'Unbound People identity' USING ERRCODE='42501'; END IF;
 mid:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_action='prepare' THEN
  IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
  IF p_upload IS NOT NULL OR p_filename IS NULL OR length(p_filename) NOT BETWEEN 1 AND 250 OR p_filename~'[[:cntrl:]/]' OR position(chr(92) in p_filename)>0 OR p_size IS NULL OR p_size NOT BETWEEN 1 AND 26214400 OR p_notes IS NULL OR length(p_notes)>4000 THEN RAISE EXCEPTION 'Invalid file metadata' USING ERRCODE='22023';END IF;
  IF p_document IS NULL THEN
   IF p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'Invalid document title' USING ERRCODE='22023';END IF;
   did:=gen_random_uuid();existing_count:=0;
  ELSE
   did:=p_document;
   SELECT x INTO d FROM jsonb_array_elements(coalesce(w.payload->'privateDocuments','[]')) x WHERE x->>'id'=did::text;
   IF d IS NULL OR d->>'ownerUid' IS DISTINCT FROM auth.uid()::text THEN RAISE EXCEPTION 'ORBIT_DOCUMENT_WRITE_DENIED' USING ERRCODE='42501';END IF;
   existing_count:=jsonb_array_length(coalesce(d->'versions','[]'));
  END IF;
  IF EXISTS(SELECT 1 FROM orbit_tenant_internal.document_uploads t WHERE t.subsidiary_id=p_subsidiary AND t.document_id=did AND t.finalized_at IS NULL AND t.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'Document upload already in progress' USING ERRCODE='55000';END IF;
  -- Limit outstanding upload reservations per user; failed uploads expire.
  IF (SELECT count(*) FROM orbit_tenant_internal.document_uploads t WHERE t.subsidiary_id=p_subsidiary AND t.uploader=auth.uid() AND t.finalized_at IS NULL AND t.expires_at>clock_timestamp())>=5 THEN RAISE EXCEPTION 'Too many pending uploads' USING ERRCODE='55000';END IF;
  vid:=gen_random_uuid();path:=p_subsidiary::text||'/'||did::text||'/'||vid::text;
  INSERT INTO orbit_tenant_internal.document_uploads(id,subsidiary_id,document_id,uploader,uploader_people_id,object_path,title,filename,size_bytes,notes,version_no,expires_at)
  VALUES(vid,p_subsidiary,did,auth.uid(),actor_people_id,path,coalesce(d->>'title',btrim(p_title)),p_filename,p_size,p_notes,existing_count+1,clock_timestamp()+interval '15 minutes');
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',did,'upload_id',vid,'object_path',path,'version_no',existing_count+1);
 ELSIF p_action='finalize' THEN
  SELECT * INTO u FROM orbit_tenant_internal.document_uploads t WHERE t.id=p_upload AND t.subsidiary_id=p_subsidiary AND t.uploader=auth.uid() AND t.uploader_people_id=actor_people_id FOR UPDATE;
  IF NOT FOUND OR p_document IS DISTINCT FROM u.document_id THEN RAISE EXCEPTION 'ORBIT_UPLOAD_DENIED' USING ERRCODE='42501';END IF;
  IF u.finalized_at IS NOT NULL THEN RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',u.document_id,'revision',w.revision);END IF;
  IF p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
  IF u.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'Upload expired' USING ERRCODE='42501';END IF;
  SELECT x.item,x.ord INTO d,pos FROM jsonb_array_elements(coalesce(w.payload->'privateDocuments','[]')) WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=u.document_id::text;
  IF u.version_no<>coalesce(jsonb_array_length(d->'versions'),0)+1 OR (d IS NOT NULL AND d->>'ownerUid' IS DISTINCT FROM auth.uid()::text) THEN RAISE EXCEPTION 'ORBIT_DOCUMENT_VERSION_CONFLICT' USING ERRCODE='40001';END IF;
  -- Storage service, not client metadata, must confirm the object exists with the reserved size and uploader.
  IF NOT EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='orbit-subsidiary-library' AND o.name=u.object_path AND o.owner_id=auth.uid()::text AND o.metadata->>'size'=u.size_bytes::text) THEN RAISE EXCEPTION 'Uploaded file not verified' USING ERRCODE='22023';END IF;
  v:=jsonb_build_object('id',u.id,'version',u.version_no,'filename',u.filename,'size',u.size_bytes,'notes',u.notes,'objectPath',u.object_path,'by',mid,'at',clock_timestamp());
  IF d IS NULL THEN
   d:=jsonb_build_object('id',u.document_id,'title',u.title,'createdBy',mid,'ownerUid',auth.uid(),'createdAt',clock_timestamp(),'visibility',u.visibility,'category','Reference','domain','General','status','Draft','versions',jsonb_build_array(v));
   w.payload:=jsonb_set(w.payload,'{privateDocuments}',coalesce(w.payload->'privateDocuments','[]')||jsonb_build_array(d));
  ELSE
   d:=d||jsonb_build_object('versions',(d->'versions')||jsonb_build_array(v),'updatedAt',clock_timestamp());
   w.payload:=jsonb_set(w.payload,ARRAY['privateDocuments',(pos-1)::text],d,false);
  END IF;
  n:=orbit_tenant_internal.persist_document_workspace(p_subsidiary,w.revision,w.payload);
  UPDATE orbit_tenant_internal.document_uploads SET finalized_at=clock_timestamp() WHERE id=u.id;
  PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'document_version_added',jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',u.document_id,'version',u.version_no,'revision',n));
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'document_id',u.document_id,'revision',n);
 ELSE RAISE EXCEPTION 'Invalid document command' USING ERRCODE='22023';END IF;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.reset_unused_registration(p_subsidiary uuid, p_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
declare m orbit_tenant_internal.memberships%rowtype; r orbit_tenant_internal.onboarding_requests%rowtype; i orbit_tenant_internal.identities%rowtype; u auth.users%rowtype; mid text; actor text:=lower(auth.jwt()->>'email');
begin
 if auth.uid() is null or not exists(select 1 from auth.users a join orbit_tenant_internal.super_admins sa on sa.email=lower(a.email) join (select m.email,m.active as is_active,m.persona as role from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') e on e.email=sa.email where a.id=auth.uid() and lower(a.email)=actor and a.email_confirmed_at is not null and e.is_active and e.role='admin') then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 if not exists(select 1 from orbit_tenant_internal.subsidiaries where id=p_subsidiary and status='active') or p_email=actor or exists(select 1 from orbit_tenant_internal.super_admins where email=p_email) then raise exception 'Protected account or unsupported workspace'; end if;
 select * into r from orbit_tenant_internal.onboarding_requests where subsidiary_id=p_subsidiary and email=p_email order by requested_at desc limit 1 for update;
 if not found then raise exception 'No registration to reset'; end if;
 select * into m from orbit_tenant_internal.memberships where subsidiary_id=p_subsidiary and email=p_email for update;
 if not found or m.executive_role is not null or m.member_slot is null then raise exception 'Protected assignment or invalid membership'; end if;
 select * into i from orbit_tenant_internal.identities where email=p_email for update;
 if not found or (i.auth_user_id is not null and i.auth_user_id<>r.auth_user_id) then raise exception 'Identity mismatch'; end if;
 select * into u from auth.users where id=r.auth_user_id and lower(email)=p_email for update;
 if not found or u.last_sign_in_at is not null or exists(select 1 from auth.sessions where user_id=u.id) then raise exception 'Account has been used or has changed. Suspend or remove workspace access instead.'; end if;
 if exists(select 1 from orbit_tenant_internal.memberships where email=p_email and subsidiary_id<>p_subsidiary) or exists(select 1 from orbit_tenant_internal.identities where auth_user_id=u.id and email<>p_email) then raise exception 'Shared account. Remove workspace access only.'; end if;
 if exists(select 1 from orbit_tenant_internal.onboarding_requests where email=p_email and (id<>r.id or auth_user_id<>u.id)) then raise exception 'Multiple registration records require review'; end if;
 if exists(select 1 from orbit_tenant_internal.audit a where lower(a.actor)=p_email) then raise exception 'Account has an operational audit history'; end if;
 mid:='m'||m.member_slot;
 perform 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary for update;
 if exists(select 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.recovery_history_read where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.operational_records where subsidiary_id=p_subsidiary and collection<>'members' and (body::text like '%'||to_jsonb(mid)::text||'%' or body::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.cookie_ledger cl where (cl.subsidiary_id=p_subsidiary and cl.member_id=mid) or cl.actor=u.id)
 or exists(select 1 from orbit_tenant_internal.cookie_state where subsidiary_id=p_subsidiary and member_id=mid)
 or exists(select 1 from orbit_tenant_internal.intray_requests where (subsidiary_id=p_subsidiary and assigned_slot=m.member_slot) or created_by=u.id or retired_by=u.id or attention_recipient=u.id)
 or exists(select 1 from orbit_tenant_internal.document_uploads where uploader=u.id or (subsidiary_id=p_subsidiary and uploader_people_id=i.people_id))
 or exists(select 1 from orbit_tenant_internal.unified_capacity_baselines where subsidiary_id is not null and updated_by=u.id)
 or exists(select 1 from orbit_tenant_internal.activity_lease_read where holder_uid=u.id)
 or exists(select 1 from storage.objects where owner_id=u.id::text)
 then raise exception 'Member has work, storage or historical references. Remove workspace access only.'; end if;
 -- Preserve the roster slot and persona, so a fresh invitation can be issued.
 update orbit_tenant_internal.memberships set active=false where subsidiary_id=p_subsidiary and email=p_email;
 update orbit_tenant_internal.identities set auth_user_id=null,official_full_name=null where email=p_email;
 delete from orbit_tenant_internal.onboarding_invites where subsidiary_id=p_subsidiary and email=p_email;
 delete from orbit_tenant_internal.onboarding_requests where id=r.id;
 delete from auth.users where id=u.id and last_sign_in_at is null;
 if not found then raise exception 'Account changed during reset'; end if;
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor,'onboarding_reset',jsonb_build_object('subsidiary_id',p_subsidiary,'email',p_email,'request_id',r.id,'previous_status',r.status,'old_auth_user_id',u.id));
 return jsonb_build_object('saved',true,'registration_reset',true);
end
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_operational_people_identity()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE pid uuid; sid uuid; sl smallint;
BEGIN
IF TG_TABLE_NAME='document_uploads' THEN
 IF TG_OP='UPDATE' THEN IF NEW.subsidiary_id=OLD.subsidiary_id AND NEW.uploader=OLD.uploader  AND OLD.uploader_people_id IS NOT NULL THEN IF NEW.uploader_people_id IS DISTINCT FROM OLD.uploader_people_id THEN RAISE EXCEPTION 'Uploader identity mismatch' USING ERRCODE='42501'; END IF; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE i.auth_user_id=NEW.uploader AND m.subsidiary_id=NEW.subsidiary_id;
 IF pid IS NULL OR (NEW.uploader_people_id IS NOT NULL AND NEW.uploader_people_id<>pid) THEN RAISE EXCEPTION 'Uploader identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.uploader_people_id:=pid;
ELSE
 IF NEW.assigned_slot IS NULL THEN NEW.assigned_people_id:=NULL; RETURN NEW; END IF;
 IF TG_TABLE_SCHEMA='orbit_private' THEN sid:='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid; ELSE sid:=NEW.subsidiary_id; END IF;
 IF TG_OP='UPDATE' THEN IF NEW.assigned_slot IS NOT DISTINCT FROM OLD.assigned_slot AND OLD.assigned_people_id IS NOT NULL THEN NEW.assigned_people_id:=OLD.assigned_people_id; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE m.subsidiary_id=sid AND m.member_slot=NEW.assigned_slot;
 IF pid IS NULL THEN RAISE EXCEPTION 'Assignment identity missing' USING ERRCODE='42501'; END IF;
 IF TG_OP='INSERT' AND NEW.assigned_people_id IS NOT NULL AND NEW.assigned_people_id<>pid THEN RAISE EXCEPTION 'Assignment identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.assigned_people_id:=pid;
END IF; RETURN NEW; END $function$
;
ALTER TABLE orbit_tenant_internal.document_uploads DROP COLUMN slot;

-- Retire meeting decision assignment storage; retain agenda client compatibility until roster cutover.
LOCK TABLE public.orbit_meeting_decisions IN ACCESS EXCLUSIVE MODE;
DO $meeting_check$ BEGIN IF EXISTS (SELECT 1 FROM public.orbit_meeting_decisions d WHERE (d.assignee_slot IS NULL) <> (d.assignee_people_id IS NULL) OR (d.assignee_slot IS NOT NULL AND NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=d.legacy_subsidiary_id AND m.member_slot=d.assignee_slot AND i.people_id=d.assignee_people_id))) THEN RAISE EXCEPTION 'Meeting assignee People mapping unresolved'; END IF; END $meeting_check$;
CREATE OR REPLACE FUNCTION public.orbit_record_meeting_decision_v1(p_subsidiary uuid, p_request uuid, p_week date, p_decision text, p_disposition text, p_followup text, p_due date, p_assignee smallint)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE t orbit_tenant_internal.intray_requests%rowtype; f uuid; d uuid; assignee_name text; assignee_pid uuid; today date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_subsidiary AND a.persona='admin') THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
IF p_assignee IS NOT NULL THEN SELECT i.display_name,i.people_id INTO assignee_name,assignee_pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.member_slot=p_assignee AND m.active; IF NOT FOUND OR assignee_pid IS NULL THEN RAISE EXCEPTION 'Invalid assignee'; END IF; END IF;
IF p_week IS NULL OR extract(isodow from p_week)<>1 OR p_week>today OR p_disposition IS NULL OR p_disposition NOT IN ('Resolved','Carry forward','Follow-up') OR length(btrim(coalesce(p_decision,''))) NOT BETWEEN 5 AND 4000 THEN RAISE EXCEPTION 'Invalid meeting decision'; END IF;
IF p_disposition='Follow-up' THEN
IF length(btrim(coalesce(p_followup,''))) NOT BETWEEN 5 AND 200 OR p_due IS NULL OR p_due<today THEN RAISE EXCEPTION 'Follow-up title and delivery date required'; END IF;
f:=gen_random_uuid();
PERFORM orbit_tenant_internal.scoped_intray(p_subsidiary,'drop',f,NULL,NULL,jsonb_build_object('title',btrim(p_followup),'description','[FOREWARD Action] [Meeting follow-up] '||btrim(p_decision)||chr(10)||'Related agenda request: '||p_request::text,'due_date',p_due));
END IF;
SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_request AND attention_activity_id IS NULL FOR UPDATE;
IF NOT FOUND OR (coalesce(t.description,'') NOT ILIKE '[FOREWARD Discussion]%' AND coalesce(t.description,'') NOT ILIKE '[AGENDA Manual]%') THEN RAISE EXCEPTION 'Agenda item unavailable'; END IF;
IF p_week+6<(t.created_at at time zone 'Asia/Kuala_Lumpur')::date THEN RAISE EXCEPTION 'Invalid meeting week'; END IF;
IF EXISTS(SELECT 1 FROM public.orbit_meeting_decisions WHERE legacy_subsidiary_id=p_subsidiary AND request_id=p_request AND meeting_week>=p_week) THEN RAISE EXCEPTION 'Decision already recorded for this or a later week'; END IF;
INSERT INTO public.orbit_meeting_decisions(legacy_subsidiary_id,request_id,meeting_week,decision,disposition,followup_id,created_by,assignee_people_id,assignee_name) VALUES(p_subsidiary,p_request,p_week,btrim(p_decision),p_disposition,f,auth.uid(),assignee_pid,assignee_name) RETURNING id INTO d;
RETURN d;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.meeting_people_guard_v1()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$begin
if TG_OP='UPDATE' then raise exception 'Meeting decision history is immutable'; end if;
new.creator_people_id:=orbit_tenant_internal.direction_actor_people_v1(new.legacy_subsidiary_id,new.created_by);
if new.assignee_people_id is not null and not exists (select 1 from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=new.legacy_subsidiary_id and i.people_id=new.assignee_people_id and m.active) then raise exception 'Meeting assignee requires People ID' using errcode='42501'; end if;
return new; end;$function$
;
CREATE OR REPLACE FUNCTION public.orbit_weekly_agenda_v1(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ DECLARE scope record; BEGIN SELECT * INTO scope FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_subsidiary; IF NOT FOUND THEN RAISE EXCEPTION 'Workspace access denied' USING ERRCODE='42501'; END IF; RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'name',scope.name,'admin',scope.persona='admin','activities',coalesce(orbit_tenant_internal.read_snapshot(p_subsidiary)->'payload'->'activities','[]'::jsonb),'rows',coalesce((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at,t.id) FROM (SELECT id,title,description,status,due_date,created_at FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND attention_activity_id IS NULL AND (description ILIKE '[FOREWARD Discussion]%' OR description ILIKE '[AGENDA Manual]%')) t),'[]'::jsonb),'decisions',coalesce((SELECT jsonb_agg(to_jsonb(d)||jsonb_build_object('assignee_slot',(SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=d.legacy_subsidiary_id AND i.people_id=d.assignee_people_id)) ORDER BY d.meeting_week,d.id) FROM public.orbit_meeting_decisions d WHERE d.legacy_subsidiary_id=p_subsidiary),'[]'::jsonb),'roster',CASE WHEN scope.persona='admin' THEN coalesce((SELECT jsonb_agg(jsonb_build_object('member_slot',m.member_slot,'display_name',i.display_name) ORDER BY m.member_slot) FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL),'[]'::jsonb) ELSE '[]'::jsonb END); END $function$
;
ALTER TABLE public.orbit_meeting_decisions DROP COLUMN assignee_slot;

-- Replace physical Harvest beneficiary slot with permanent People identity; fail closed if new data appears before deployment.
LOCK TABLE public.orbit_harvest_credits IN ACCESS EXCLUSIVE MODE;
DO $harvest_check$ BEGIN IF EXISTS (SELECT 1 FROM public.orbit_harvest_credits) THEN RAISE EXCEPTION 'Harvest retirement blocked: reconcile historical beneficiary records first'; END IF; END $harvest_check$;
ALTER TABLE public.orbit_harvest_credits ADD COLUMN beneficiary_people_id uuid NOT NULL;
CREATE OR REPLACE FUNCTION orbit_private.harvest_bind_beneficiary()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$ BEGIN SELECT m.email INTO NEW.beneficiary_email FROM public.orbit_direction_outcomes o JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=o.legacy_subsidiary_id JOIN orbit_tenant_internal.identities i USING(email) WHERE o.request_id=NEW.request_id AND i.people_id=NEW.beneficiary_people_id AND m.active AND m.persona<>'observer'; IF NOT FOUND OR NEW.beneficiary_email IS NULL THEN RAISE EXCEPTION 'Invalid beneficiary People identity' USING ERRCODE='42501'; END IF; RETURN NEW; END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_approve_harvest_credit_v1(p_subsidiary uuid, p_id uuid, p_version integer, p_slot smallint, p_start date, p_end date, p_points numeric, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orbit_direction_outcomes%rowtype; v jsonb; line text; n integer; w record; t orbit_tenant_internal.intray_requests%rowtype; c public.orbit_direction_commitments%rowtype; a jsonb; beneficiary_pid uuid;
begin
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.persona='admin') THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF; IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy') THEN SELECT payload INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE; ELSE SELECT payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE; END IF; IF NOT FOUND OR jsonb_typeof(w.payload->'activities') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid workspace'; END IF; SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE; if not found or t.status is distinct from 'Organised' or t.title not like '[New Shoot] %' then raise exception 'Current organised improvement required'; end if;
select * into c from public.orbit_direction_commitments where request_id=p_id and legacy_subsidiary_id=p_subsidiary for update;
if not found or c.committed_at is null or c.lead_slot is distinct from t.assigned_slot then raise exception 'Current commitment required'; end if;
select count(*) into n from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id);
if n<>1 then raise exception 'Exactly one linked activity required'; end if;
select x into a from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id);
if a->>'id' is distinct from c.activity_id or a->>'ownerId' is distinct from 'm'||c.lead_slot::text or not (coalesce(a->>'status','')='Done' or coalesce(a->>'stage','')='Done') or coalesce(a->>'status','') in ('Cancelled','Archived') or coalesce(a->>'stage','') in ('Cancelled','Archived') then raise exception 'Current completed activity required'; end if;
lock table public.orbit_harvest_credits in share row exclusive mode;
select * into o from public.orbit_direction_outcomes where request_id=p_id and legacy_subsidiary_id=p_subsidiary for update;
if not found or o.status<>'Accepted' or o.version is distinct from p_version or o.commitment_version is distinct from c.version or o.activity_id is distinct from c.activity_id or o.lead_slot is distinct from c.lead_slot or o.reviewed_by is null or o.reviewed_by=o.submitted_by or o.submitted_by=auth.uid() then raise exception 'Current independently accepted outcome required'; end if;
if not exists(select 1 from orbit_tenant_internal.intray_requests where subsidiary_id=p_subsidiary and id=p_id and title like '[New Shoot] %') then raise exception 'Improvement required'; end if;
select count(*),min(x) into n,line from regexp_split_to_table(o.evidence,E'\\r?\
') x where x like 'HARVEST: %';
if n<>1 then raise exception 'One measurement required'; end if;
v:=substring(line from 10)::jsonb;
if v->>'category' is distinct from 'capacity' or v->>'unit' is distinct from 'points' or jsonb_typeof(v->'baseline') is distinct from 'number' or jsonb_typeof(v->'actual') is distinct from 'number' then raise exception 'Capacity measurement required'; end if;
if p_points is null or p_points<=0 or p_points> (v->>'baseline')::numeric-(v->>'actual')::numeric or (v->>'actual')::numeric<0 then raise exception 'Credit exceeds measured benefit'; end if;
if v->>'start' is null or v->>'end' is null or (v->>'start')::date>(v->>'end')::date or (v->>'end')::date>(now() at time zone 'Asia/Kuala_Lumpur')::date or coalesce(btrim(v->>'scope'),'')='' or coalesce(btrim(v->>'proof'),'')='' then raise exception 'Complete measurement evidence required'; end if;
if p_start is null or p_end is null or p_start<current_date or p_end<p_start or p_start<=(v->>'end')::date or p_end-p_start>364 then raise exception 'Invalid future credit period'; end if;
select i.people_id into beneficiary_pid from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary and m.member_slot=p_slot and m.active and m.persona<>'observer'; if beneficiary_pid is null then raise exception 'Active beneficiary required'; end if;
if exists(select 1 from public.orbit_harvest_credits h join public.orbit_direction_outcomes ho on ho.request_id=h.request_id where ho.legacy_subsidiary_id=p_subsidiary and h.beneficiary_people_id=beneficiary_pid and h.period_start<=p_end and h.period_end>=p_start) then raise exception 'Overlapping credit requires reconciliation'; end if;
insert into public.orbit_harvest_credits(request_id,outcome_version,beneficiary_people_id,period_start,period_end,points,reconciliation_note,approved_by) values(p_id,p_version,beneficiary_pid,p_start,p_end,p_points,p_note,auth.uid());
end $function$
;
CREATE OR REPLACE FUNCTION public.orbit_valid_harvest_credits_v1(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF; return coalesce((select jsonb_agg(jsonb_build_object('request_id',h.request_id,'outcome_version',h.outcome_version,'beneficiary_people_id',h.beneficiary_people_id,'beneficiary_slot',(SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND i.people_id=h.beneficiary_people_id),'period_start',h.period_start,'period_end',h.period_end,'points',h.points)) from public.orbit_harvest_credits h join orbit_tenant_internal.intray_requests t on t.id=h.request_id and t.subsidiary_id=p_subsidiary join public.orbit_direction_outcomes o on o.request_id=t.id and o.legacy_subsidiary_id=p_subsidiary join public.orbit_direction_commitments c on c.request_id=t.id and c.legacy_subsidiary_id=p_subsidiary cross join lateral (select orbit_tenant_internal.read_snapshot(p_subsidiary)->'payload' as payload) w where t.status='Organised' and t.title like '[New Shoot] %' and o.status='Accepted' and o.version=h.outcome_version and o.commitment_version=c.version and o.activity_id=c.activity_id and o.lead_slot=c.lead_slot and c.lead_slot=t.assigned_slot and c.committed_at is not null and o.reviewed_by is not null and o.reviewed_by<>o.submitted_by and h.period_end >= (now() at time zone 'Asia/Kuala_Lumpur')::date and exists(select 1 from (select m.email,m.active as is_active,m.persona as role,i.people_id from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary) e where e.people_id=h.beneficiary_people_id and e.is_active and e.role<>'observer') and (select count(*) from jsonb_array_elements(w.payload->'activities') a where orbit_tenant_internal.intray_compat_link_matches(a,t.id))=1 and exists(select 1 from jsonb_array_elements(w.payload->'activities') a where (orbit_tenant_internal.intray_compat_link_matches(a,t.id)) and a->>'id'=c.activity_id and a->>'ownerId'='m'||c.lead_slot::text and (a->>'status'='Done' or a->>'stage'='Done') and lower(coalesce(a->>'status','')) not in ('cancelled','canceled','archived') and lower(coalesce(a->>'stage','')) not in ('cancelled','canceled','archived'))),'[]'::jsonb);
end; $function$
;
CREATE OR REPLACE FUNCTION public.foreward_harvest_ledger_v1(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ BEGIN IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary AND w.persona='admin' AND orbit_tenant_internal.has_assigned_authority(w.subsidiary_id,'foreward')) THEN RAISE EXCEPTION 'Executive access denied' USING ERRCODE='42501'; END IF; RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'credits',coalesce((SELECT jsonb_agg(to_jsonb(h)||jsonb_build_object('beneficiary_slot',(SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND i.people_id=h.beneficiary_people_id)) ORDER BY h.approved_at DESC) FROM public.orbit_harvest_credits h JOIN public.orbit_direction_outcomes o ON o.request_id=h.request_id WHERE o.legacy_subsidiary_id=p_subsidiary),'[]'::jsonb),'beneficiaries',coalesce((SELECT jsonb_agg(jsonb_build_object('slot',m.member_slot,'people_id',i.people_id,'name',i.display_name) ORDER BY m.member_slot) FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL),'[]'::jsonb)); END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_legacy_people_records_v2(p_subsidiary uuid, p_register text, p_offset integer DEFAULT 0, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
PERFORM orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,NULL);
IF p_offset IS NULL OR p_offset<0 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
CASE p_register
WHEN 'tray' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'assigned_slot')||jsonb_build_object('assigned_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.assigned_slot)) ORDER BY t.id),'[]') INTO result
 FROM (SELECT id,title,status,assigned_slot,updated_at,retired_at,retirement_reason FROM public.orbit_intray ORDER BY id OFFSET p_offset LIMIT p_limit) t;
WHEN 'commitments' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'lead_slot')||jsonb_build_object('lead_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.lead_slot)) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_commitments WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'outcomes' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'lead_slot')||jsonb_build_object('lead_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.lead_slot)) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_outcomes WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'credits' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT h.request_id,h.outcome_version,h.beneficiary_people_id,h.period_start,h.period_end FROM public.orbit_harvest_credits h JOIN public.orbit_direction_outcomes o ON o.request_id=h.request_id AND o.legacy_subsidiary_id=p_subsidiary ORDER BY h.request_id OFFSET p_offset LIMIT p_limit) t;
ELSE RAISE EXCEPTION 'Unknown register' USING ERRCODE='22023';
END CASE;
RETURN result;
END $function$
;
ALTER POLICY harvest_credit_read ON public.orbit_harvest_credits USING ((SELECT auth.uid()) IS NOT NULL AND EXISTS (SELECT 1 FROM public.orbit_canonical_account_v1 a WHERE a.email=lower((SELECT auth.jwt())->>'email') AND a.is_active) AND EXISTS (SELECT 1 FROM public.orbit_direction_outcomes o WHERE o.request_id=orbit_harvest_credits.request_id AND o.legacy_subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid));
ALTER TABLE public.orbit_harvest_credits DROP COLUMN beneficiary_slot;

-- Retire stored commitment and outcome lead slots. Lead identity is derived from the already-protected actor People ID.
LOCK TABLE public.orbit_direction_commitments, public.orbit_direction_outcomes IN ACCESS EXCLUSIVE MODE;
DO $direction_check$ BEGIN IF EXISTS (SELECT 1 FROM public.orbit_direction_commitments) OR EXISTS (SELECT 1 FROM public.orbit_direction_outcomes) THEN RAISE EXCEPTION 'Direction retirement blocked: reconcile historical lead records first'; END IF; END $direction_check$;
ALTER TABLE public.orbit_direction_commitments ADD COLUMN lead_people_id uuid GENERATED ALWAYS AS (acknowledged_people_id) STORED NOT NULL;
ALTER TABLE public.orbit_direction_outcomes ADD COLUMN lead_people_id uuid GENERATED ALWAYS AS (submitted_people_id) STORED NOT NULL;
ALTER TABLE public.orbit_direction_commitments ADD CONSTRAINT commitment_lead_people_pair CHECK (committed_people_id IS NULL OR committed_people_id=lead_people_id);
ALTER TABLE public.orbit_direction_outcomes ADD CONSTRAINT outcome_review_independent_people CHECK (reviewed_people_id IS NULL OR reviewed_people_id<>lead_people_id);
CREATE OR REPLACE FUNCTION orbit_tenant_internal.foreward_people_lifecycle(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb; commitments jsonb; outcomes jsonb;
BEGIN
IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_EXECUTIVE_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
result:=public.foreward_direction_lifecycle_v1(p_subsidiary);
RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_direction_response_v1(p_subsidiary uuid, p_id uuid, p_action text, p_expected_version integer, p_due date DEFAULT NULL::date, p_outcome text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor_pid uuid; w record; t orbit_tenant_internal.intray_requests%rowtype; a jsonb; n integer; prior public.orbit_direction_commitments%rowtype; saved public.orbit_direction_commitments%rowtype; prior_json jsonb; valid_prior boolean;
begin
 SELECT i.people_id INTO actor_pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.authorized_workspaces() x ON x.subsidiary_id=m.subsidiary_id WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona IN ('admin','member','lead','pm') AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email'); IF actor_pid IS NULL THEN RAISE EXCEPTION 'Active working persona required' USING ERRCODE='42501'; END IF; IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy') THEN SELECT payload,revision INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE; ELSE SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE; END IF; IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable'; END IF; SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE;  if not found or t.status<>'Organised' or t.description not ilike '[FOREWARD %' then raise exception 'Direction is not organised'; end if;
 select count(*) into n from jsonb_array_elements(w.payload->'activities') v where orbit_tenant_internal.intray_compat_link_matches(v,p_id);
 if n<>1 then raise exception 'Direction requires exactly one linked activity'; end if;
 select v into a from jsonb_array_elements(w.payload->'activities') v where orbit_tenant_internal.intray_compat_link_matches(v,p_id);
 if orbit_core_adapter.people_id(p_subsidiary,a->>'ownerId') is distinct from actor_pid or t.assigned_people_id is distinct from actor_pid then raise exception 'Only the current assigned lead may respond' using errcode='42501'; end if;
 if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is already closed'; end if;
 select * into prior from public.orbit_direction_commitments where request_id=p_id and legacy_subsidiary_id=p_subsidiary for update;
 if found then prior_json=to_jsonb(prior); end if;
 if coalesce(prior.version,0) is distinct from p_expected_version then raise exception 'Response changed; refresh before submitting'; end if;
 valid_prior=coalesce(prior.lead_people_id=actor_pid and prior.activity_id=a->>'id' and prior.acknowledged_by=auth.uid(),false);
 if p_action='acknowledge' then
 if valid_prior then return to_jsonb(prior); end if;
 insert into public.orbit_direction_commitments(legacy_subsidiary_id,request_id,activity_id,acknowledged_by) values(p_subsidiary,p_id,a->>'id',auth.uid()) on conflict(request_id) do update set activity_id=excluded.activity_id,acknowledged_by=excluded.acknowledged_by,acknowledged_at=now(),committed_by=null,committed_at=null,committed_due=null,expected_outcome=null,version=orbit_direction_commitments.version+1 WHERE orbit_direction_commitments.legacy_subsidiary_id=p_subsidiary returning * into saved;
 elsif p_action='commit' then
 if not valid_prior then raise exception 'Acknowledge the current assignment first'; end if;
 if p_due is null or p_due < (now() at time zone 'Asia/Kuala_Lumpur')::date or length(btrim(coalesce(p_outcome,''))) not between 5 and 2000 then raise exception 'Enter a future or current delivery date and expected outcome'; end if;
 update public.orbit_direction_commitments set committed_by=auth.uid(),committed_at=now(),committed_due=p_due,expected_outcome=btrim(p_outcome),version=version+1 where request_id=p_id and legacy_subsidiary_id=p_subsidiary returning * into saved;
 else raise exception 'Unknown response action';
 end if;
 IF saved.request_id IS NULL THEN RAISE EXCEPTION 'Request identifier unavailable'; END IF; insert into orbit_private.direction_commitment_log(request_id,action,actor,before_state,after_state) values(p_id,p_action,auth.uid(),prior_json,to_jsonb(saved));
 return to_jsonb(saved);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.orbit_outcome_response_v1(p_subsidiary uuid, p_id uuid, p_action text, p_version integer, p_outcome text, p_evidence text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor_pid uuid; r text; w record; t orbit_tenant_internal.intray_requests%rowtype; a jsonb; c public.orbit_direction_commitments%rowtype; o public.orbit_direction_outcomes%rowtype; saved public.orbit_direction_outcomes%rowtype; n integer;
begin
 SELECT i.people_id,m.persona INTO actor_pid,r FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.authorized_workspaces() x ON x.subsidiary_id=m.subsidiary_id WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona IN ('admin','member','lead','pm') AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email'); IF actor_pid IS NULL THEN RAISE EXCEPTION 'Working account required' USING ERRCODE='42501'; END IF; IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy') THEN SELECT payload,revision INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE; ELSE SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE; END IF; IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable'; END IF; SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE; if not found or t.status<>'Organised' or coalesce(t.description,'') not ilike '[FOREWARD %' then raise exception 'Direction unavailable'; end if;
select count(*) into n from jsonb_array_elements(w.payload->'activities') v where orbit_tenant_internal.intray_compat_link_matches(v,p_id);
if n<>1 then raise exception 'Exactly one linked activity required'; end if;
select v into a from jsonb_array_elements(w.payload->'activities') v where orbit_tenant_internal.intray_compat_link_matches(v,p_id);
if lower(coalesce(a->>'status','')) in ('cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('cancelled','canceled','archived') or not (lower(coalesce(a->>'status','')) in ('done','complete','completed','closed') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed')) then raise exception 'Work must be completed and not cancelled'; end if;
select * into c from public.orbit_direction_commitments where request_id=p_id and legacy_subsidiary_id=p_subsidiary;
if not found or c.committed_at is null or c.activity_id is distinct from a->>'id' or orbit_core_adapter.people_id(p_subsidiary,a->>'ownerId') is distinct from c.lead_people_id or t.assigned_people_id is distinct from c.lead_people_id then raise exception 'Current commitment required'; end if;
select * into o from public.orbit_direction_outcomes where request_id=p_id and legacy_subsidiary_id=p_subsidiary for update;
if coalesce(o.version,0) is distinct from p_version then raise exception 'Outcome changed; refresh'; end if;
if p_action='submit' then
if actor_pid<>c.lead_people_id or c.committed_by is distinct from auth.uid() then raise exception 'Only committed lead may submit'; end if;
if o.status in ('Accepted','Submitted') and o.commitment_version=c.version and o.activity_id=c.activity_id then raise exception 'Outcome already submitted or accepted'; end if;
if length(btrim(coalesce(p_outcome,''))) not between 5 and 4000 or length(btrim(coalesce(p_evidence,''))) not between 5 and 4000 then raise exception 'Outcome and evidence required'; end if;
insert into public.orbit_direction_outcomes(legacy_subsidiary_id,request_id,activity_id,commitment_version,submitted_by,outcome,evidence,status) values(p_subsidiary,p_id,c.activity_id,c.version,auth.uid(),btrim(p_outcome),btrim(p_evidence),'Submitted') on conflict(request_id) do update set activity_id=excluded.activity_id,commitment_version=excluded.commitment_version,submitted_by=excluded.submitted_by,submitted_at=now(),outcome=excluded.outcome,evidence=excluded.evidence,status='Submitted',reviewed_by=null,reviewed_at=null,review_note=null,version=orbit_direction_outcomes.version+1 WHERE orbit_direction_outcomes.legacy_subsidiary_id=p_subsidiary returning * into saved;
elsif p_action in ('accept','return') then
if r<>'admin' or o.submitted_by=auth.uid() then raise exception 'Independent administrator review required'; end if;
if o.status is distinct from 'Submitted' or o.commitment_version is distinct from c.version or o.activity_id is distinct from c.activity_id then raise exception 'Current submission required'; end if;
if length(coalesce(p_note,''))>4000 or (p_action='return' and length(btrim(coalesce(p_note,'')))<5) then raise exception 'Review reason required for return'; end if;
update public.orbit_direction_outcomes set status=case when p_action='accept' then 'Accepted' else 'Returned' end,reviewed_by=auth.uid(),reviewed_at=now(),review_note=btrim(coalesce(p_note,'')),version=version+1 where request_id=p_id and legacy_subsidiary_id=p_subsidiary returning * into saved;
else raise exception 'Unknown action'; end if;
IF saved.request_id IS NULL THEN RAISE EXCEPTION 'Request identifier unavailable'; END IF; insert into orbit_private.outcome_log(request_id,actor,action,before_state,after_state) values(p_id,auth.uid(),p_action,to_jsonb(o),to_jsonb(saved));
return to_jsonb(saved);
end;$function$
;
CREATE OR REPLACE FUNCTION public.orbit_approve_harvest_credit_v1(p_subsidiary uuid, p_id uuid, p_version integer, p_slot smallint, p_start date, p_end date, p_points numeric, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.orbit_direction_outcomes%rowtype; v jsonb; line text; n integer; w record; t orbit_tenant_internal.intray_requests%rowtype; c public.orbit_direction_commitments%rowtype; a jsonb; beneficiary_pid uuid;
begin
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.persona='admin') THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF; IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy') THEN SELECT payload INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE; ELSE SELECT payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE; END IF; IF NOT FOUND OR jsonb_typeof(w.payload->'activities') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid workspace'; END IF; SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE; if not found or t.status is distinct from 'Organised' or t.title not like '[New Shoot] %' then raise exception 'Current organised improvement required'; end if;
select * into c from public.orbit_direction_commitments where request_id=p_id and legacy_subsidiary_id=p_subsidiary for update;
if not found or c.committed_at is null or c.lead_people_id is distinct from t.assigned_people_id then raise exception 'Current commitment required'; end if;
select count(*) into n from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id);
if n<>1 then raise exception 'Exactly one linked activity required'; end if;
select x into a from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id);
if a->>'id' is distinct from c.activity_id or orbit_core_adapter.people_id(p_subsidiary,a->>'ownerId') is distinct from c.lead_people_id or not (coalesce(a->>'status','')='Done' or coalesce(a->>'stage','')='Done') or coalesce(a->>'status','') in ('Cancelled','Archived') or coalesce(a->>'stage','') in ('Cancelled','Archived') then raise exception 'Current completed activity required'; end if;
lock table public.orbit_harvest_credits in share row exclusive mode;
select * into o from public.orbit_direction_outcomes where request_id=p_id and legacy_subsidiary_id=p_subsidiary for update;
if not found or o.status<>'Accepted' or o.version is distinct from p_version or o.commitment_version is distinct from c.version or o.activity_id is distinct from c.activity_id or o.lead_people_id is distinct from c.lead_people_id or o.reviewed_by is null or o.reviewed_by=o.submitted_by or o.submitted_by=auth.uid() then raise exception 'Current independently accepted outcome required'; end if;
if not exists(select 1 from orbit_tenant_internal.intray_requests where subsidiary_id=p_subsidiary and id=p_id and title like '[New Shoot] %') then raise exception 'Improvement required'; end if;
select count(*),min(x) into n,line from regexp_split_to_table(o.evidence,E'\\r?\
') x where x like 'HARVEST: %';
if n<>1 then raise exception 'One measurement required'; end if;
v:=substring(line from 10)::jsonb;
if v->>'category' is distinct from 'capacity' or v->>'unit' is distinct from 'points' or jsonb_typeof(v->'baseline') is distinct from 'number' or jsonb_typeof(v->'actual') is distinct from 'number' then raise exception 'Capacity measurement required'; end if;
if p_points is null or p_points<=0 or p_points> (v->>'baseline')::numeric-(v->>'actual')::numeric or (v->>'actual')::numeric<0 then raise exception 'Credit exceeds measured benefit'; end if;
if v->>'start' is null or v->>'end' is null or (v->>'start')::date>(v->>'end')::date or (v->>'end')::date>(now() at time zone 'Asia/Kuala_Lumpur')::date or coalesce(btrim(v->>'scope'),'')='' or coalesce(btrim(v->>'proof'),'')='' then raise exception 'Complete measurement evidence required'; end if;
if p_start is null or p_end is null or p_start<current_date or p_end<p_start or p_start<=(v->>'end')::date or p_end-p_start>364 then raise exception 'Invalid future credit period'; end if;
select i.people_id into beneficiary_pid from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary and m.member_slot=p_slot and m.active and m.persona<>'observer'; if beneficiary_pid is null then raise exception 'Active beneficiary required'; end if;
if exists(select 1 from public.orbit_harvest_credits h join public.orbit_direction_outcomes ho on ho.request_id=h.request_id where ho.legacy_subsidiary_id=p_subsidiary and h.beneficiary_people_id=beneficiary_pid and h.period_start<=p_end and h.period_end>=p_start) then raise exception 'Overlapping credit requires reconciliation'; end if;
insert into public.orbit_harvest_credits(request_id,outcome_version,beneficiary_people_id,period_start,period_end,points,reconciliation_note,approved_by) values(p_id,p_version,beneficiary_pid,p_start,p_end,p_points,p_note,auth.uid());
end $function$
;
CREATE OR REPLACE FUNCTION public.orbit_valid_harvest_credits_v1(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF; return coalesce((select jsonb_agg(jsonb_build_object('request_id',h.request_id,'outcome_version',h.outcome_version,'beneficiary_people_id',h.beneficiary_people_id,'beneficiary_slot',(SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND i.people_id=h.beneficiary_people_id),'period_start',h.period_start,'period_end',h.period_end,'points',h.points)) from public.orbit_harvest_credits h join orbit_tenant_internal.intray_requests t on t.id=h.request_id and t.subsidiary_id=p_subsidiary join public.orbit_direction_outcomes o on o.request_id=t.id and o.legacy_subsidiary_id=p_subsidiary join public.orbit_direction_commitments c on c.request_id=t.id and c.legacy_subsidiary_id=p_subsidiary cross join lateral (select orbit_tenant_internal.read_snapshot(p_subsidiary)->'payload' as payload) w where t.status='Organised' and t.title like '[New Shoot] %' and o.status='Accepted' and o.version=h.outcome_version and o.commitment_version=c.version and o.activity_id=c.activity_id and o.lead_people_id=c.lead_people_id and c.lead_people_id=t.assigned_people_id and c.committed_at is not null and o.reviewed_by is not null and o.reviewed_by<>o.submitted_by and h.period_end >= (now() at time zone 'Asia/Kuala_Lumpur')::date and exists(select 1 from (select m.email,m.active as is_active,m.persona as role,i.people_id from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary) e where e.people_id=h.beneficiary_people_id and e.is_active and e.role<>'observer') and (select count(*) from jsonb_array_elements(w.payload->'activities') a where orbit_tenant_internal.intray_compat_link_matches(a,t.id))=1 and exists(select 1 from jsonb_array_elements(w.payload->'activities') a where (orbit_tenant_internal.intray_compat_link_matches(a,t.id)) and a->>'id'=c.activity_id and orbit_core_adapter.people_id(p_subsidiary,a->>'ownerId')=c.lead_people_id and (a->>'status'='Done' or a->>'stage'='Done') and lower(coalesce(a->>'status','')) not in ('cancelled','canceled','archived') and lower(coalesce(a->>'stage','')) not in ('cancelled','canceled','archived'))),'[]'::jsonb);
end; $function$
;
CREATE OR REPLACE FUNCTION public.orbit_legacy_people_records_v2(p_subsidiary uuid, p_register text, p_offset integer DEFAULT 0, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
PERFORM orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,NULL);
IF p_offset IS NULL OR p_offset<0 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
CASE p_register
WHEN 'tray' THEN
 SELECT coalesce(jsonb_agg((to_jsonb(t)-'assigned_slot')||jsonb_build_object('assigned_people_id',orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,t.assigned_slot)) ORDER BY t.id),'[]') INTO result
 FROM (SELECT id,title,status,assigned_slot,updated_at,retired_at,retirement_reason FROM public.orbit_intray ORDER BY id OFFSET p_offset LIMIT p_limit) t;
WHEN 'commitments' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_commitments WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'outcomes' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_outcomes WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'credits' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT h.request_id,h.outcome_version,h.beneficiary_people_id,h.period_start,h.period_end FROM public.orbit_harvest_credits h JOIN public.orbit_direction_outcomes o ON o.request_id=h.request_id AND o.legacy_subsidiary_id=p_subsidiary ORDER BY h.request_id OFFSET p_offset LIMIT p_limit) t;
ELSE RAISE EXCEPTION 'Unknown register' USING ERRCODE='22023';
END CASE;
RETURN result;
END $function$
;
ALTER TABLE public.orbit_direction_commitments DROP COLUMN lead_slot;
ALTER TABLE public.orbit_direction_outcomes DROP COLUMN lead_slot;

-- Retire physical In-tray assignment slots; maintain read-only compatibility projection for recovery and health consumers.
LOCK TABLE orbit_tenant_internal.intray_requests IN ACCESS EXCLUSIVE MODE;
DO $intray_check$ BEGIN IF EXISTS (SELECT 1 FROM orbit_tenant_internal.intray_requests t WHERE (t.assigned_slot IS NULL)<>(t.assigned_people_id IS NULL) OR (t.assigned_slot IS NOT NULL AND NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=t.subsidiary_id AND m.member_slot=t.assigned_slot AND i.people_id=t.assigned_people_id))) THEN RAISE EXCEPTION 'In-tray People attribution unresolved'; END IF; END $intray_check$;
CREATE OR REPLACE VIEW public.orbit_intray AS  SELECT id,
    title,
    description,
    start_date,
    due_date,
    category,
    status,
    (SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=intray_requests.subsidiary_id AND i.people_id=intray_requests.assigned_people_id) AS assigned_slot,
    created_by,
    created_at,
    updated_at,
    organised_at,
    retired_at,
    retired_by,
    retirement_reason,
    assigned_people_id
   FROM orbit_tenant_internal.intray_requests
  WHERE subsidiary_id = 'e572a86b-aba4-422f-b404-2d28f30eb324'::uuid AND attention_activity_id IS NULL AND (CURRENT_USER = 'postgres'::name OR auth.uid() IS NOT NULL AND (EXISTS ( SELECT 1
           FROM ( SELECT memberships.email,
                    memberships.active AS is_active
                   FROM orbit_tenant_internal.memberships
                  WHERE memberships.subsidiary_id = 'e572a86b-aba4-422f-b404-2d28f30eb324'::uuid) e
          WHERE e.email = lower(auth.jwt() ->> 'email'::text) AND e.is_active)));
CREATE OR REPLACE FUNCTION orbit_tenant_internal.health_request_records(p_subsidiary uuid)
 RETURNS TABLE(id uuid, title text, description text, status text, assigned_slot smallint, created_at timestamp with time zone, updated_at timestamp with time zone, due_date date, activity_id text, version bigint)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 SELECT t.id,t.title,t.description,t.status,t.assigned_slot,t.created_at,t.updated_at,t.due_date,NULL::text,NULL::bigint
 FROM public.orbit_intray t WHERE EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.status='legacy' AND s.name='NexPipo')
 UNION ALL
 SELECT t.id,t.title,t.description,t.status,(SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=t.subsidiary_id AND i.people_id=t.assigned_people_id),t.created_at,t.updated_at,t.due_date,t.activity_id,t.version
 FROM orbit_tenant_internal.intray_requests t WHERE t.subsidiary_id=p_subsidiary AND t.attention_activity_id IS NULL AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.status='active')
$function$
;
CREATE OR REPLACE FUNCTION public.orbit_reconcile_request_v1(p_subsidiary uuid, p_id uuid, p_action text, p_reason text, p_expected_revision bigint, p_expected_updated_at timestamp with time zone, p_expected_version bigint DEFAULT NULL::bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; s record; payload jsonb; rev bigint; t record; n bigint; activity jsonb; lead_slot integer; next_status text; legacy boolean;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_activity_actor(p_subsidiary);
 IF actor.persona<>'admin' OR NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 IF length(btrim(coalesce(p_reason,''))) NOT BETWEEN 5 AND 1000 OR p_action IS NULL OR p_action NOT IN ('complete_routing','reopen_request') THEN RAISE EXCEPTION 'Invalid reconciliation command' USING ERRCODE='22023'; END IF;
 SELECT status INTO STRICT s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary; legacy:=s.status='legacy';
 IF legacy THEN
  SELECT w.payload,w.revision INTO payload,rev FROM public.orbit_workspace w WHERE w.id='main' FOR UPDATE;
 ELSE
  SELECT w.payload,w.revision INTO payload,rev FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=p_subsidiary AND w.activated_at IS NOT NULL FOR UPDATE;
 END IF;
 IF NOT FOUND OR rev IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'Workspace changed; refresh health check' USING ERRCODE='40001'; END IF;
 IF legacy THEN PERFORM 1 FROM public.orbit_intray WHERE id=p_id FOR UPDATE;
 ELSE PERFORM 1 FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE; END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501'; END IF;
 SELECT * INTO STRICT t FROM orbit_tenant_internal.health_request_records(p_subsidiary) q WHERE q.id=p_id;
 IF t.updated_at IS DISTINCT FROM p_expected_updated_at OR (NOT legacy AND t.version IS DISTINCT FROM p_expected_version) THEN RAISE EXCEPTION 'Request changed; refresh health check' USING ERRCODE='40001'; END IF;
 SELECT count(*) INTO n FROM jsonb_array_elements(payload->'activities') v WHERE orbit_tenant_internal.health_activity_link(v,p_id,t.activity_id,legacy);
 IF p_action='complete_routing' THEN
  IF t.status<>'In-tray' OR n<>1 THEN RAISE EXCEPTION 'Request is not eligible for completion'; END IF;
  SELECT v INTO STRICT activity FROM jsonb_array_elements(payload->'activities') v WHERE orbit_tenant_internal.health_activity_link(v,p_id,t.activity_id,legacy);
  IF NOT legacy AND activity->>'sourceIntrayId' IS DISTINCT FROM p_id::text THEN RAISE EXCEPTION 'Linked activity has no valid request identity'; END IF;
  IF coalesce(activity->>'ownerId','') !~ '^m[1-9][0-9]{0,4}$' OR nullif(activity->>'id','') IS NULL THEN RAISE EXCEPTION 'Linked activity has no valid lead or identity'; END IF;
  lead_slot:=substring(activity->>'ownerId' from 2)::integer;
  IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.member_slot=lead_slot AND m.active AND m.persona<>'observer') THEN RAISE EXCEPTION 'Linked activity lead is inactive'; END IF;
  next_status:='Organised';
 ELSE
  IF t.status<>'Organised' OR n<>0 THEN RAISE EXCEPTION 'Request is not eligible for reopening'; END IF;
  next_status:='In-tray';
 END IF;
 IF legacy THEN
  UPDATE public.orbit_intray SET status=next_status,category=CASE WHEN next_status='Organised' THEN 'General work' ELSE 'Uncategorised' END,assigned_people_id=orbit_core_adapter.people_id(p_subsidiary,'m'||lead_slot),organised_at=CASE WHEN next_status='Organised' THEN now() ELSE NULL END,updated_at=now() WHERE id=p_id;
 ELSE
  UPDATE orbit_tenant_internal.intray_requests SET status=next_status,activity_id=CASE WHEN next_status='Organised' THEN activity->>'id' ELSE NULL END,category=CASE WHEN next_status='Organised' THEN 'General work' ELSE 'Uncategorised' END,assigned_people_id=orbit_core_adapter.people_id(p_subsidiary,'m'||lead_slot),organised_at=CASE WHEN next_status='Organised' THEN now() ELSE NULL END,updated_at=now(),version=version+1 WHERE subsidiary_id=p_subsidiary AND id=p_id;
 END IF;
 PERFORM orbit_tenant_internal.record_subsidiary_audit(actor.email,'intray_reconciliation',jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'action',p_action,'reason',btrim(p_reason),'before_status',t.status,'after_status',next_status,'prior_activity_id',t.activity_id,'activity_id',activity->>'id','workspace_revision',rev,'prior_version',t.version));
 RETURN 'Reconciliation recorded';
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_reconnect_activity(p_request uuid, p_activity text, p_revision bigint, p_updated timestamp with time zone, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; a jsonb; n bigint; idx integer;
begin
if auth.uid() is null or not exists(select 1 from (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') a where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status is distinct from 'Organised' then raise exception 'Request changed; rerun checks'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id)) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id or activity_id=p_activity) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id or activity_id=p_activity) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where activity_id='tray_'||t.id::text) then raise exception 'Conflicting links or dependent records'; end if;
if p_activity is null or p_activity='' or (select count(*) from jsonb_array_elements(w.payload->'activities') x where x->>'id'=p_activity)<>1 then raise exception 'Activity missing or duplicate'; end if;
select x, (ord-1)::integer into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as j(x,ord) where x->>'id'=p_activity;
if coalesce(a->>'sourceIntrayId','')<>'' or left(p_activity,5)='tray_' or t.assigned_slot is null or a->>'ownerId' is distinct from 'm'||t.assigned_slot::text then raise exception 'Activity already linked or owner mismatch'; end if;
if lower(coalesce(a->>'status','')) in ('cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('cancelled','canceled','archived') then raise exception 'Activity cancelled or archived'; end if;
if p_confirm is null then return jsonb_build_object('eligible',true,'request_title',t.title,'activity_title',a->>'title'); end if;
if p_confirm is distinct from 'RECONNECT ACTIVITY' then raise exception 'Confirmation required'; end if;
n=public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'sourceIntrayId'],to_jsonb(t.id::text),true));
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'reconnect',jsonb_build_object('prior_status',t.status,'prior_people_id',t.assigned_people_id,'prior_slot',t.assigned_slot,'prior_revision',w.revision,'activity_id',p_activity));
PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('activity_id',p_activity,'revision',n));
return jsonb_build_object('reconnected',true,'revision',n);
end; $function$
;
CREATE OR REPLACE FUNCTION public.orbit_reconnect_replace(p_request uuid, p_revision bigint, p_updated timestamp with time zone, p_reason text, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype; a jsonb; n bigint; actor_slot integer;
begin
if auth.uid() is null or not exists(select 1 from (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') a where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
if p_reason is null or char_length(btrim(p_reason)) not between 20 and 2000 then raise exception 'Provide a recovery reason of 20–2000 characters'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status is distinct from 'Organised' or t.assigned_slot is null then raise exception 'Request changed or has no assigned lead'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id) or lower(btrim(x->>'title'))=lower(btrim(t.title))) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id or activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id or activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) then raise exception 'Existing activity or dependent record requires manual review'; end if;
select member_slot into actor_slot from (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') a where email=lower(auth.jwt()->>'email') and is_active and role='admin';
if actor_slot is null or not exists(select 1 from (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') a where member_slot=t.assigned_slot and is_active and role<>'observer') then raise exception 'Active recovery creator and assigned lead required'; end if;
a=jsonb_build_object('id','tray_'||t.id::text,'sourceIntrayId',t.id::text,'recoveryReplacement',true,'title',t.title,'notes',coalesce(t.description,''),'ownerId','m'||t.assigned_slot::text,'createdBy','m'||actor_slot::text,'createdAt',to_char(now() at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),'date',coalesce(t.due_date::text,''),'startDate',coalesce(t.start_date::text,''),'type','To-do','status','Planned','stage','To do','priority','Normal','progress',0,'storyPoints',0,'blocked',false,'customerId','','dependsOn','','location','','sprintId','','time','','coLeadId','');
if p_confirm is null then return jsonb_build_object('eligible',true,'activity',a); end if;
if p_confirm is distinct from 'CREATE REPLACEMENT' then raise exception 'Confirmation required'; end if;
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'replacement',jsonb_build_object('prior_status',t.status,'prior_people_id',t.assigned_people_id,'prior_slot',t.assigned_slot,'prior_revision',w.revision,'reason',p_reason,'activity_id',a->>'id','creator_slot',actor_slot));
n=public.orbit_write_workspace(w.revision,jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(a)));

PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('action','replacement','activity_id',a->>'id','reason',p_reason,'revision',n));
return jsonb_build_object('created',true,'revision',n);
end; $function$
;
CREATE OR REPLACE FUNCTION public.orbit_reconnect_return(p_request uuid, p_revision bigint, p_updated timestamp with time zone, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype;
begin
if auth.uid() is null or not exists(select 1 from (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') a where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status is distinct from 'Organised' then raise exception 'Request changed; rerun checks'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') a where orbit_tenant_internal.intray_compat_link_matches(a,t.id)) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where activity_id='tray_'||t.id::text) then raise exception 'Linked records exist; manual review required'; end if;
if p_confirm is null then return jsonb_build_object('eligible',true,'title',t.title,'request_id',t.id,'status','In-tray'); end if;
if p_confirm is distinct from 'RETURN TO IN-TRAY' then raise exception 'Confirmation required'; end if;
update public.orbit_intray set status='In-tray',category='Uncategorised',assigned_people_id=null,organised_at=null,updated_at=now() where id=t.id;
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'return',jsonb_build_object('prior_status',t.status,'prior_people_id',t.assigned_people_id,'prior_slot',t.assigned_slot,'prior_revision',w.revision));
PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('status',t.status,'assigned_slot',t.assigned_slot),jsonb_build_object('status','In-tray'));
return jsonb_build_object('returned',true,'request_id',t.id);
end; $function$
;
CREATE OR REPLACE FUNCTION public.foreward_subsidiary_dashboard_v1(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ DECLARE result jsonb; requests jsonb; BEGIN result:=public.foreward_subsidiary_snapshot_v1(p_subsidiary); SELECT coalesce(jsonb_agg(jsonb_build_object('id',t.id,'title',t.title,'description',t.description,'status',t.status,'category',t.category,'start_date',t.start_date,'due_date',t.due_date,'created_at',t.created_at,'assigned_people_id',t.assigned_people_id,'assigned_slot',(SELECT m.member_slot FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=t.subsidiary_id AND i.people_id=t.assigned_people_id),'activity_id',t.activity_id) ORDER BY t.created_at DESC,t.id),'[]'::jsonb) INTO requests FROM orbit_tenant_internal.intray_requests t WHERE t.subsidiary_id=p_subsidiary AND t.attention_activity_id IS NULL; RETURN result || jsonb_build_object('tray',requests); END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.intray_legacy_metadata()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE linked text; link_count integer;
BEGIN
 IF NEW.subsidiary_id IS NULL THEN
   NEW.subsidiary_id:='e572a86b-aba4-422f-b404-2d28f30eb324';
 END IF;
 IF NEW.subsidiary_id <> 'e572a86b-aba4-422f-b404-2d28f30eb324' THEN RETURN NEW; END IF;
 IF current_user <> 'postgres' THEN
  IF TG_OP <> 'INSERT' OR auth.uid() IS NULL OR NEW.created_by IS DISTINCT FROM auth.uid()
   OR NOT orbit_tenant_internal.has_assigned_authority(NEW.subsidiary_id,'intray_submission') THEN
    RAISE EXCEPTION 'Assigned authority required' USING ERRCODE='42501';
  END IF;
  IF NEW.status <> 'In-tray' OR NEW.attention_activity_id IS NOT NULL THEN RAISE EXCEPTION 'Invalid request'; END IF;
 END IF;
 IF NEW.attention_activity_id IS NOT NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN
  NEW.version:=greatest(OLD.version+1,NEW.version);
  NEW.updated_at:=now();
  IF OLD.status='Retired' THEN RAISE EXCEPTION 'Retired history is protected'; END IF;
 END IF;
 IF NEW.status='Organised' THEN
  SELECT count(*),min(a->>'id') INTO link_count,linked FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') a WHERE w.id='main' AND (orbit_tenant_internal.intray_compat_link_matches(a,NEW.id));
  IF link_count<>1 OR linked IS NULL THEN RAISE EXCEPTION 'Organised request must have exactly one linked activity'; END IF;
  NEW.activity_id:=linked;
  NEW.category:='General work';
  NEW.organised_at:=coalesce(NEW.organised_at,now());
  IF NEW.assigned_people_id IS NULL THEN
    SELECT orbit_core_adapter.people_id(NEW.subsidiary_id,a->>'ownerId') INTO NEW.assigned_people_id FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') a WHERE w.id='main' AND a->>'id'=linked AND a->>'ownerId' ~ '^m[1-9][0-9]{0,3}$';
  END IF;
 ELSIF NEW.status='In-tray' THEN
  NEW.activity_id:=NULL;NEW.category:='Uncategorised';NEW.assigned_people_id:=NULL;NEW.organised_at:=NULL;
 ELSIF NEW.status='Retired' THEN
  NEW.activity_id:=NULL; NEW.retired_at:=coalesce(NEW.retired_at,now());
 END IF;
 RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_retire_request(p_request uuid, p_revision bigint, p_updated timestamp with time zone, p_reason text, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; t public.orbit_intray%rowtype;
begin
if auth.uid() is null or not exists(select 1 from (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') a where email=lower(auth.jwt()->>'email') and is_active and role='admin') then raise exception 'ORBIT_ADMIN_REQUIRED' using errcode='42501'; end if;
if NOT orbit_tenant_internal.intray_retirement_reason_valid(p_reason) then raise exception 'Provide a retirement reason of 20–2000 characters'; end if;
select * into w from public.orbit_workspace where id='main' for update;
if not found or w.revision is distinct from p_revision then raise exception 'Workspace changed; rerun checks'; end if;
select * into t from public.orbit_intray where id=p_request for update;
if not found or t.updated_at is distinct from p_updated or t.status not in ('Organised','In-tray') then raise exception 'Request changed; rerun checks'; end if;
if jsonb_typeof(w.payload->'activities') is distinct from 'array' then raise exception 'Invalid workspace'; end if;
if exists(select 1 from jsonb_array_elements(w.payload->'activities') x where orbit_tenant_internal.intray_compat_link_matches(x,t.id)) or exists(select 1 from public.orbit_direction_commitments where request_id=t.id) or exists(select 1 from public.orbit_direction_outcomes where request_id=t.id) or exists(select 1 from public.orbit_harvest_credits where request_id=t.id) or exists(select 1 from public.orbit_workpack_links where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_commitments where activity_id='tray_'||t.id::text) or exists(select 1 from public.orbit_direction_outcomes where activity_id='tray_'||t.id::text) then raise exception 'Linked records exist; manual review required'; end if;
if p_confirm is null then return jsonb_build_object('eligible',true,'title',t.title); end if;
if p_confirm is distinct from 'RETIRE REQUEST' then raise exception 'Confirmation required'; end if;
update public.orbit_intray set status='Retired',retired_at=now(),retired_by=auth.uid(),retirement_reason=btrim(p_reason),updated_at=now() where id=t.id;
insert into orbit_private.recovery_receipts(request_id,actor_id,action,evidence) values(t.id,auth.uid(),'retire',jsonb_build_object('prior_status',t.status,'prior_people_id',t.assigned_people_id,'prior_slot',t.assigned_slot,'prior_revision',w.revision,'reason',p_reason));
PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.reconnect',t.id::text,jsonb_build_object('status',t.status),jsonb_build_object('status','Retired','reason',p_reason));
return jsonb_build_object('retired',true);
end; $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.scoped_intray(p_subsidiary uuid, p_action text, p_id uuid DEFAULT NULL::uuid, p_version bigint DEFAULT NULL::bigint, p_revision bigint DEFAULT NULL::bigint, p_fields jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE a record;actor record;w record;t orbit_tenant_internal.intray_requests%rowtype; mid text; lead text; co text; customer text;project text;start_on date;due_on date;title text;description text;notes text;act jsonb;newp jsonb;nextrev bigint;rows jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status IN ('active','legacy');
 IF auth.uid() IS NULL OR NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 PERFORM orbit_tenant_internal.shared_ui_context(p_subsidiary);
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC,r.id),'[]') INTO rows FROM (SELECT q.id,q.title,q.description,q.start_date,q.due_date,q.status,q.activity_id,q.created_at,q.updated_at,q.version,q.retirement_reason FROM orbit_tenant_internal.intray_requests q WHERE q.subsidiary_id=p_subsidiary AND q.attention_activity_id IS NULL ORDER BY q.created_at DESC,q.id LIMIT 1001) r;
  IF jsonb_array_length(rows)>1000 THEN RAISE EXCEPTION 'In-tray exceeds display limit; contact administrator';END IF;
  RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'records',rows,'can_drop',orbit_tenant_internal.has_assigned_authority(p_subsidiary,'intray_submission'),'can_route',a.persona='admin');
 END IF;
 IF p_action IS NULL OR p_action NOT IN ('drop','route','retire') OR p_id IS NULL OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid In-tray command' USING ERRCODE='22023';END IF;
 IF a.status='legacy' THEN
 SELECT x.role AS persona,x.member_slot,x.email INTO STRICT actor FROM (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m where m.subsidiary_id=p_subsidiary) x JOIN auth.users u ON u.id=auth.uid() AND lower(u.email)=x.email WHERE x.email=lower(auth.jwt()->>'email') AND x.is_active AND x.member_slot IS NOT NULL FOR SHARE OF x;
 ELSE
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 END IF;
 IF actor.persona<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 -- Lock the same snapshot before request rows for every mutation, including executive drops.
 IF a.status='legacy' THEN
 SELECT payload,revision INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE;
 ELSE
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable' USING ERRCODE='42501';END IF;
 IF p_action='drop' THEN
  IF NOT orbit_tenant_internal.has_assigned_authority(p_subsidiary,'intray_submission') THEN RAISE EXCEPTION 'Assigned In-tray submission authority required' USING ERRCODE='42501';END IF;
  title:=btrim(p_fields->>'title');description:=coalesce(p_fields->>'description','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;
  IF title IS NULL OR length(title) NOT BETWEEN 1 AND 200 OR length(description)>10000 OR (start_on IS NOT NULL AND due_on IS NOT NULL AND start_on>due_on) THEN RAISE EXCEPTION 'Invalid request' USING ERRCODE='22023';END IF;
  INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,start_date,due_date,created_by) VALUES(p_subsidiary,p_id,title,description,start_on,due_on,auth.uid()) ON CONFLICT(subsidiary_id,id) DO NOTHING;
  SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
  IF t.attention_activity_id IS NOT NULL OR t.created_by IS DISTINCT FROM auth.uid() OR t.title IS DISTINCT FROM title OR t.description IS DISTINCT FROM description OR t.start_date IS DISTINCT FROM start_on OR t.due_date IS DISTINCT FROM due_on THEN RAISE EXCEPTION 'Request identifier already used' USING ERRCODE='22023';END IF;
 ELSE
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable' USING ERRCODE='42501';END IF;
  IF p_version IS DISTINCT FROM t.version OR p_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Request or workspace changed; reload' USING ERRCODE='40001';END IF;
  IF t.status<>'In-tray' THEN RAISE EXCEPTION 'Request already organised or retired' USING ERRCODE='22023';END IF;
  IF p_action='retire' THEN
   notes:=btrim(p_fields->>'reason');
   IF NOT orbit_tenant_internal.intray_retirement_reason_valid(notes) THEN RAISE EXCEPTION 'Retirement reason required (20–2000 characters)' USING ERRCODE='22023';END IF;
   IF a.status='legacy' THEN
    PERFORM public.orbit_retire_request(p_id,w.revision,t.updated_at,notes,'RETIRE REQUEST');
    SELECT * INTO STRICT t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
   ELSE
   UPDATE orbit_tenant_internal.intray_requests SET status='Retired',retirement_reason=notes,retired_by=auth.uid(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
   END IF;
  ELSE
   lead:=p_fields->>'lead';co:=coalesce(p_fields->>'co_lead','');customer:=coalesce(p_fields->>'customer','');project:=coalesce(p_fields->>'project','');start_on:=nullif(p_fields->>'start_date','')::date;due_on:=nullif(p_fields->>'due_date','')::date;notes:=coalesce(p_fields->>'notes','');
   IF lead IS NULL OR lead=co OR NOT orbit_tenant_internal.intray_route_dates_valid(start_on,due_on) OR length(notes)>10000 THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
   IF a.status='legacy' THEN
    IF NOT EXISTS(SELECT 1 FROM (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m where m.subsidiary_id=p_subsidiary) m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=lead FOR SHARE OF m) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM (select m.email,m.active as is_active,m.persona as role,m.member_slot from orbit_tenant_internal.memberships m where m.subsidiary_id=p_subsidiary) m JOIN auth.users u ON lower(u.email)=m.email WHERE m.is_active AND m.role<>'observer' AND 'm'||m.member_slot=co FOR SHARE OF m)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   ELSE
   IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=lead FOR SHARE OF m,i) OR (co<>'' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=co FOR SHARE OF m,i)) THEN RAISE EXCEPTION 'Choose active members of this subsidiary' USING ERRCODE='42501';END IF;
   END IF;
   IF customer<>'' AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'customers') x WHERE x->>'id'=customer) THEN RAISE EXCEPTION 'Customer unavailable' USING ERRCODE='42501';END IF;
   
   PERFORM orbit_tenant_internal.resolve_routing_project(w.payload,project,customer);
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x WHERE orbit_tenant_internal.intray_compat_link_matches(x,p_id)) THEN RAISE EXCEPTION 'Request already linked; review existing activity' USING ERRCODE='40001';END IF;
   act:=jsonb_build_object('id','tray_'||p_id::text,'sourceIntrayId',p_id::text,'source','FOREWARD','title',t.title,'createdBy',mid,'assignedBy',mid,'ownerId',lead,'coLeadId',co,'type','To-do','date',due_on::text,'startDate',start_on::text,'time','','status','Planned','stage','To do','priority','Normal','notes',concat_ws(chr(10),nullif(t.description,''),nullif(notes,'')),'customerId',customer,'projectId',project,'createdAt',now(),'storyPoints',2,'progress',0,'sprintId','','dependsOn','','blocked',false,'location','','checklist','[]'::jsonb);
   newp:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(act));
   IF pg_column_size(newp)>3000000 THEN RAISE EXCEPTION 'Workspace exceeds 3 MB';END IF;
   IF a.status='legacy' THEN
     nextrev:=public.orbit_write_workspace(w.revision,newp);
   ELSE
     nextrev:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,orbit_core_adapter.canonical_workspace_payload(p_subsidiary,newp));
   END IF;
   UPDATE orbit_tenant_internal.intray_requests SET status='Organised',activity_id=act->>'id',assigned_people_id=orbit_core_adapter.people_id(p_subsidiary,lead),category='General work',organised_at=now(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  END IF;
 END IF;
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'intray_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'version',t.version));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_id,'activity_id',t.activity_id,'version',t.version,'revision',coalesce(nextrev,w.revision));
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.reset_unused_registration(p_subsidiary uuid, p_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
declare m orbit_tenant_internal.memberships%rowtype; r orbit_tenant_internal.onboarding_requests%rowtype; i orbit_tenant_internal.identities%rowtype; u auth.users%rowtype; mid text; actor text:=lower(auth.jwt()->>'email');
begin
 if auth.uid() is null or not exists(select 1 from auth.users a join orbit_tenant_internal.super_admins sa on sa.email=lower(a.email) join (select m.email,m.active as is_active,m.persona as role from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') e on e.email=sa.email where a.id=auth.uid() and lower(a.email)=actor and a.email_confirmed_at is not null and e.is_active and e.role='admin') then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 if not exists(select 1 from orbit_tenant_internal.subsidiaries where id=p_subsidiary and status='active') or p_email=actor or exists(select 1 from orbit_tenant_internal.super_admins where email=p_email) then raise exception 'Protected account or unsupported workspace'; end if;
 select * into r from orbit_tenant_internal.onboarding_requests where subsidiary_id=p_subsidiary and email=p_email order by requested_at desc limit 1 for update;
 if not found then raise exception 'No registration to reset'; end if;
 select * into m from orbit_tenant_internal.memberships where subsidiary_id=p_subsidiary and email=p_email for update;
 if not found or m.executive_role is not null or m.member_slot is null then raise exception 'Protected assignment or invalid membership'; end if;
 select * into i from orbit_tenant_internal.identities where email=p_email for update;
 if not found or (i.auth_user_id is not null and i.auth_user_id<>r.auth_user_id) then raise exception 'Identity mismatch'; end if;
 select * into u from auth.users where id=r.auth_user_id and lower(email)=p_email for update;
 if not found or u.last_sign_in_at is not null or exists(select 1 from auth.sessions where user_id=u.id) then raise exception 'Account has been used or has changed. Suspend or remove workspace access instead.'; end if;
 if exists(select 1 from orbit_tenant_internal.memberships where email=p_email and subsidiary_id<>p_subsidiary) or exists(select 1 from orbit_tenant_internal.identities where auth_user_id=u.id and email<>p_email) then raise exception 'Shared account. Remove workspace access only.'; end if;
 if exists(select 1 from orbit_tenant_internal.onboarding_requests where email=p_email and (id<>r.id or auth_user_id<>u.id)) then raise exception 'Multiple registration records require review'; end if;
 if exists(select 1 from orbit_tenant_internal.audit a where lower(a.actor)=p_email) then raise exception 'Account has an operational audit history'; end if;
 mid:='m'||m.member_slot;
 perform 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary for update;
 if exists(select 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.recovery_history_read where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.operational_records where subsidiary_id=p_subsidiary and collection<>'members' and (body::text like '%'||to_jsonb(mid)::text||'%' or body::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.cookie_ledger cl where (cl.subsidiary_id=p_subsidiary and cl.member_id=mid) or cl.actor=u.id)
 or exists(select 1 from orbit_tenant_internal.cookie_state where subsidiary_id=p_subsidiary and member_id=mid)
 or exists(select 1 from orbit_tenant_internal.intray_requests where (subsidiary_id=p_subsidiary and assigned_people_id=i.people_id) or created_by=u.id or retired_by=u.id or attention_recipient=u.id)
 or exists(select 1 from orbit_tenant_internal.document_uploads where uploader=u.id or (subsidiary_id=p_subsidiary and uploader_people_id=i.people_id))
 or exists(select 1 from orbit_tenant_internal.unified_capacity_baselines where subsidiary_id is not null and updated_by=u.id)
 or exists(select 1 from orbit_tenant_internal.activity_lease_read where holder_uid=u.id)
 or exists(select 1 from storage.objects where owner_id=u.id::text)
 then raise exception 'Member has work, storage or historical references. Remove workspace access only.'; end if;
 -- Preserve the roster slot and persona, so a fresh invitation can be issued.
 update orbit_tenant_internal.memberships set active=false where subsidiary_id=p_subsidiary and email=p_email;
 update orbit_tenant_internal.identities set auth_user_id=null,official_full_name=null where email=p_email;
 delete from orbit_tenant_internal.onboarding_invites where subsidiary_id=p_subsidiary and email=p_email;
 delete from orbit_tenant_internal.onboarding_requests where id=r.id;
 delete from auth.users where id=u.id and last_sign_in_at is null;
 if not found then raise exception 'Account changed during reset'; end if;
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor,'onboarding_reset',jsonb_build_object('subsidiary_id',p_subsidiary,'email',p_email,'request_id',r.id,'previous_status',r.status,'old_auth_user_id',u.id));
 return jsonb_build_object('saved',true,'registration_reset',true);
end
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.foreward_people_dashboard(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb; tray jsonb;
BEGIN
IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_EXECUTIVE_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
result:=public.foreward_subsidiary_dashboard_v1(p_subsidiary);
SELECT coalesce(jsonb_agg((t-'assigned_slot') ORDER BY ord),'[]'::jsonb) INTO tray FROM jsonb_array_elements(result->'tray') WITH ORDINALITY z(t,ord);
RETURN result||jsonb_build_object('payload',orbit_core_adapter.canonical_workspace_payload(p_subsidiary,result->'payload'),'tray',tray);
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_legacy_people_records_v2(p_subsidiary uuid, p_register text, p_offset integer DEFAULT 0, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
PERFORM orbit_tenant_internal.legacy_scoped_people_id(p_subsidiary,NULL);
IF p_offset IS NULL OR p_offset<0 OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
CASE p_register
WHEN 'tray' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id),'[]') INTO result
 FROM (SELECT id,title,status,assigned_people_id,updated_at,retired_at,retirement_reason FROM public.orbit_intray ORDER BY id OFFSET p_offset LIMIT p_limit) t;
WHEN 'commitments' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_commitments WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'outcomes' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT * FROM public.orbit_direction_outcomes WHERE legacy_subsidiary_id=p_subsidiary ORDER BY request_id OFFSET p_offset LIMIT p_limit) t;
WHEN 'credits' THEN
 SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.request_id),'[]') INTO result
 FROM (SELECT h.request_id,h.outcome_version,h.beneficiary_people_id,h.period_start,h.period_end FROM public.orbit_harvest_credits h JOIN public.orbit_direction_outcomes o ON o.request_id=h.request_id AND o.legacy_subsidiary_id=p_subsidiary ORDER BY h.request_id OFFSET p_offset LIMIT p_limit) t;
ELSE RAISE EXCEPTION 'Unknown register' USING ERRCODE='22023';
END CASE;
RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_operational_people_identity()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE pid uuid; sid uuid; sl smallint;
BEGIN
IF TG_TABLE_NAME='document_uploads' THEN
 IF TG_OP='UPDATE' THEN IF NEW.subsidiary_id=OLD.subsidiary_id AND NEW.uploader=OLD.uploader  AND OLD.uploader_people_id IS NOT NULL THEN IF NEW.uploader_people_id IS DISTINCT FROM OLD.uploader_people_id THEN RAISE EXCEPTION 'Uploader identity mismatch' USING ERRCODE='42501'; END IF; RETURN NEW; END IF; END IF;
 SELECT i.people_id INTO pid FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE i.auth_user_id=NEW.uploader AND m.subsidiary_id=NEW.subsidiary_id;
 IF pid IS NULL OR (NEW.uploader_people_id IS NOT NULL AND NEW.uploader_people_id<>pid) THEN RAISE EXCEPTION 'Uploader identity mismatch' USING ERRCODE='42501'; END IF;
 NEW.uploader_people_id:=pid;
ELSE
 IF NEW.assigned_people_id IS NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN IF NEW.subsidiary_id=OLD.subsidiary_id AND NEW.assigned_people_id IS NOT DISTINCT FROM OLD.assigned_people_id THEN RETURN NEW; END IF; END IF;
 IF NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE m.subsidiary_id=NEW.subsidiary_id AND i.people_id=NEW.assigned_people_id AND m.active AND m.persona<>'observer') THEN RAISE EXCEPTION 'Assignment identity missing or inactive' USING ERRCODE='42501'; END IF;
END IF; RETURN NEW; END $function$
;
ALTER TABLE orbit_tenant_internal.intray_requests DROP COLUMN assigned_slot;

-- Retire legacy calendar event owner slots without changing sync configuration or event contents.
LOCK TABLE public.orbit_google_events IN ACCESS EXCLUSIVE MODE;
ALTER TABLE public.orbit_google_events ADD COLUMN owner_people_id uuid;
DO $calendar_slot_check$ BEGIN IF EXISTS (SELECT 1 FROM public.orbit_google_events e WHERE e.owner_slot IS NOT NULL AND NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid AND m.member_slot=e.owner_slot AND i.people_id IS NOT NULL)) THEN RAISE EXCEPTION 'Calendar owner People mapping unresolved'; END IF; END $calendar_slot_check$;
UPDATE public.orbit_google_events e SET owner_people_id=(SELECT i.people_id FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid AND m.member_slot=e.owner_slot) WHERE e.owner_slot IS NOT NULL;
CREATE OR REPLACE FUNCTION public.orbit_calendar_assignment_v1(p_id text, p_project_id uuid, p_customer_id text, p_owner_slot smallint, p_internal_notes text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ DECLARE saved text; owner_pid uuid; BEGIN IF NOT EXISTS(SELECT 1 FROM public.orbit_canonical_account_v1 a WHERE a.is_active AND a.role IN ('admin','lead','pm')) THEN RAISE EXCEPTION 'Calendar assignment denied' USING ERRCODE='42501'; END IF; IF p_owner_slot IS NOT NULL THEN IF p_owner_slot NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Invalid legacy calendar owner' USING ERRCODE='22023'; END IF; SELECT i.people_id INTO owner_pid FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid AND m.member_slot=p_owner_slot AND m.active AND m.persona<>'observer'; IF owner_pid IS NULL THEN RAISE EXCEPTION 'Invalid calendar People identity' USING ERRCODE='42501'; END IF; END IF; IF length(p_internal_notes)>3000 THEN RAISE EXCEPTION 'Notes too long' USING ERRCODE='22023'; END IF; UPDATE public.orbit_google_events SET project_id=p_project_id,customer_id=p_customer_id,owner_people_id=owner_pid,internal_notes=p_internal_notes WHERE id=p_id AND active RETURNING id INTO saved; IF saved IS NULL THEN RAISE EXCEPTION 'Active event not found' USING ERRCODE='22023'; END IF; RETURN jsonb_build_object('id',saved); END $function$
;
ALTER TABLE public.orbit_google_events DROP COLUMN owner_slot;

-- Retire numbered Super Admin slots while keeping the two approved identities and email-based authorization intact.
LOCK TABLE orbit_tenant_internal.super_admins IN ACCESS EXCLUSIVE MODE;
ALTER TABLE orbit_tenant_internal.super_admins ADD COLUMN people_id uuid;
UPDATE orbit_tenant_internal.super_admins sa SET people_id=i.people_id FROM orbit_tenant_internal.identities i WHERE i.email=sa.email;
DO $super_admin_roster$ DECLARE roster_check text; BEGIN
IF (SELECT count(*) FROM orbit_tenant_internal.super_admins)<>2 OR (SELECT count(DISTINCT people_id) FROM orbit_tenant_internal.super_admins)<>2 THEN RAISE EXCEPTION 'Two approved Super Admin identities must be present'; END IF;
SELECT string_agg(format('(email=%L AND people_id=%L::uuid)',email,people_id),' OR ' ORDER BY people_id) INTO roster_check FROM orbit_tenant_internal.super_admins;
EXECUTE format('ALTER TABLE orbit_tenant_internal.super_admins ADD CONSTRAINT super_admins_approved_people CHECK (%s)',roster_check);
END $super_admin_roster$;
ALTER TABLE orbit_tenant_internal.super_admins ALTER COLUMN people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.super_admins DROP CONSTRAINT super_admins_pkey;
ALTER TABLE orbit_tenant_internal.super_admins ADD CONSTRAINT super_admins_pkey PRIMARY KEY(people_id);
ALTER TABLE orbit_tenant_internal.super_admins DROP COLUMN slot;

DO $cleanup$
DECLARE sid uuid; w record; mirror_revision bigint; nextp jsonb; slots text[]:=ARRAY['m3','m4','m5','m6']; actual_revision bigint; actual_payload jsonb;
BEGIN
 SELECT id INTO STRICT sid FROM orbit_tenant_internal.subsidiaries WHERE name='PipoNex Ops' AND status='active';
 SELECT payload,revision INTO STRICT w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=sid AND activated_at IS NOT NULL FOR UPDATE;
 SELECT revision INTO STRICT mirror_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=sid FOR UPDATE;
 IF mirror_revision IS DISTINCT FROM w.revision OR orbit_tenant_internal.assemble_operational_payload_raw(sid) IS DISTINCT FROM w.payload THEN RAISE EXCEPTION 'Placeholder migration baseline parity failed'; END IF;
 IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=ANY(slots) AND NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=sid AND 'm'||m.member_slot=x->>'id')) THEN RETURN; END IF;
 IF (SELECT count(*) FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=ANY(slots) AND x->>'name'='Member '||substring(x->>'id' from 2) AND (x-'id'-'name'-'color')='{}'::jsonb)<>4 OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships WHERE subsidiary_id=sid AND 'm'||member_slot=ANY(slots)) OR EXISTS(SELECT 1 FROM jsonb_each(w.payload) z(k,v) CROSS JOIN unnest(slots) slot WHERE k<>'members' AND v::text ~ ('"'||slot||'([|"]|$)')) THEN RAISE EXCEPTION 'Placeholder safety check failed'; END IF;
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_state WHERE subsidiary_id=sid AND member_id=ANY(slots)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.cookie_ledger WHERE subsidiary_id=sid AND member_id=ANY(slots)) OR EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=sid AND holder_slot IN (3,4,5,6)) THEN RAISE EXCEPTION 'Dependent records exist'; END IF;
 nextp:=jsonb_set(w.payload,'{members}',(SELECT jsonb_agg(x ORDER BY ord) FROM jsonb_array_elements(w.payload->'members') WITH ORDINALITY z(x,ord) WHERE NOT (x->>'id'=ANY(slots))));
 IF jsonb_array_length(nextp->'members')<>jsonb_array_length(w.payload->'members')-4 OR nextp-'members' IS DISTINCT FROM w.payload-'members' THEN RAISE EXCEPTION 'Unexpected placeholder changes'; END IF;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=nextp,revision=w.revision+1,updated_at=now() WHERE subsidiary_id=sid AND revision=w.revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'Placeholder revision conflict'; END IF;
 SELECT revision,payload INTO STRICT actual_revision,actual_payload FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=sid;
 SELECT revision INTO STRICT mirror_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=sid;
 IF actual_revision<>w.revision+1 OR mirror_revision<>actual_revision OR actual_payload IS DISTINCT FROM nextp OR orbit_tenant_internal.assemble_operational_payload_raw(sid) IS DISTINCT FROM nextp THEN RAISE EXCEPTION 'Placeholder migration persistence mismatch'; END IF;
END $cleanup$;

-- Bind the existing membership register to its permanent People identity. Retain the temporary slot field only for legacy workspace compatibility.
LOCK TABLE orbit_tenant_internal.identities,orbit_tenant_internal.memberships IN SHARE ROW EXCLUSIVE MODE;
ALTER TABLE orbit_tenant_internal.identities ADD CONSTRAINT identities_email_people_key UNIQUE(email,people_id);
ALTER TABLE orbit_tenant_internal.memberships ADD COLUMN people_id uuid;
UPDATE orbit_tenant_internal.memberships m SET people_id=i.people_id FROM orbit_tenant_internal.identities i WHERE i.email=m.email;
ALTER TABLE orbit_tenant_internal.memberships ALTER COLUMN people_id SET NOT NULL;
ALTER TABLE orbit_tenant_internal.memberships ADD CONSTRAINT memberships_subsidiary_people_key UNIQUE(subsidiary_id,people_id);
ALTER TABLE orbit_tenant_internal.memberships ADD CONSTRAINT memberships_people_identity_fk FOREIGN KEY(email,people_id) REFERENCES orbit_tenant_internal.identities(email,people_id) ON DELETE RESTRICT;
CREATE OR REPLACE FUNCTION orbit_core_adapter.people_id(p_subsidiary uuid, p_slot text)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result uuid;
BEGIN
IF p_subsidiary IS NULL OR p_slot IS NULL OR p_slot !~ '^m[0-9]+$' THEN RAISE EXCEPTION 'Invalid scoped identity' USING ERRCODE='22023'; END IF;
SELECT m.people_id INTO STRICT result FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND 'm'||m.member_slot=p_slot;
IF result IS NULL THEN RAISE EXCEPTION 'Unmapped People identity' USING ERRCODE='22023'; END IF;
RETURN result;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.direction_actor_people_v1(p_subsidiary uuid, p_actor uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$declare v uuid; begin if p_actor is null then return null; end if; select m.people_id into v from orbit_tenant_internal.identities i join orbit_tenant_internal.memberships m on m.email=i.email where i.auth_user_id=p_actor and m.subsidiary_id=p_subsidiary and m.active; if v is null then raise exception 'Decision actor requires active subsidiary People identity' using errcode='42501'; end if; return v; end;$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.guard_onboarding_activation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE pid uuid;
begin
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i WHERE i.email=new.email;
IF pid IS NULL OR (new.people_id IS NOT NULL AND new.people_id<>pid) THEN RAISE EXCEPTION 'Membership People identity mismatch' USING ERRCODE='42501'; END IF;
IF TG_OP='UPDATE' THEN IF old.people_id IS DISTINCT FROM pid THEN RAISE EXCEPTION 'Membership People identity is immutable' USING ERRCODE='42501'; END IF; END IF;
new.people_id:=pid;
if new.active and (exists(select 1 from orbit_tenant_internal.onboarding_requests r where r.email=new.email and r.status in ('pending','rejected')) or exists(select 1 from orbit_tenant_internal.onboarding_invites i where i.email=new.email and i.consumed_at is not null and not exists(select 1 from orbit_tenant_internal.onboarding_requests r where r.email=i.email and r.subsidiary_id=i.subsidiary_id and r.status='approved'))) then raise exception 'Registration requires administrator approval' using errcode='42501'; end if;
return new;
end $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.capture_membership_security_event()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE b jsonb; a jsonb; k text; sid uuid;
BEGIN
IF TG_OP <> 'INSERT' THEN b:=jsonb_build_object('role',OLD.persona,'active',OLD.active,'people_id',OLD.people_id,'slot',OLD.member_slot,'executive_role',OLD.executive_role); k:=OLD.email; sid:=OLD.subsidiary_id; END IF;
IF TG_OP <> 'DELETE' THEN a:=jsonb_build_object('role',NEW.persona,'active',NEW.active,'people_id',NEW.people_id,'slot',NEW.member_slot,'executive_role',NEW.executive_role); k:=NEW.email; sid:=NEW.subsidiary_id; END IF;
IF TG_OP <> 'UPDATE' OR a IS DISTINCT FROM b THEN
PERFORM orbit_tenant_internal.record_security_event(auth.uid(),'account.membership.'||lower(TG_OP),sid::text||':'||k,b,a);
END IF;
RETURN NULL;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_core_adapter.member_slot(p_subsidiary uuid, p_id text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result text;
BEGIN
IF p_subsidiary IS NULL OR p_id IS NULL THEN RAISE EXCEPTION 'Invalid scoped identity' USING ERRCODE='22023'; END IF;
SELECT 'm'||m.member_slot INTO STRICT result FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.people_id=p_id::uuid;
IF result IS NULL THEN RAISE EXCEPTION 'Unmapped member slot' USING ERRCODE='22023'; END IF;
RETURN result;
END $function$
;
DROP TRIGGER orbit_guard_onboarding_activation ON orbit_tenant_internal.memberships;
CREATE TRIGGER orbit_guard_onboarding_activation BEFORE INSERT OR UPDATE OF active,email,people_id ON orbit_tenant_internal.memberships FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.guard_onboarding_activation();
CREATE OR REPLACE FUNCTION orbit_tenant_internal.universal_people_actor(sid uuid)
RETURNS TABLE(persona text,people_id uuid,email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $f$
BEGIN
RETURN QUERY SELECT m.persona,m.people_id,i.email FROM orbit_tenant_internal.subsidiaries s JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id JOIN orbit_tenant_internal.identities i ON i.email=m.email
WHERE s.id=sid AND (s.status='active' OR (s.status='legacy' AND s.name='NexPipo')) AND m.active AND m.persona<>'observer' AND m.people_id IS NOT NULL AND auth.uid() IS NOT NULL AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email') FOR SHARE OF s,m,i;
IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
END $f$;

-- Make existing identity conversion safe for both persisted formats during the final cutover.
CREATE OR REPLACE FUNCTION orbit_core_adapter.people_id(p_subsidiary uuid,p_slot text) RETURNS uuid LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE result uuid; BEGIN
IF p_subsidiary IS NULL OR p_slot IS NULL THEN RAISE EXCEPTION 'Invalid scoped identity' USING ERRCODE='22023'; END IF;
IF p_slot ~ '^m[0-9]+$' THEN SELECT m.people_id INTO result FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND 'm'||m.member_slot=p_slot;
ELSIF p_slot ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN SELECT m.people_id INTO result FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.people_id=p_slot::uuid;
ELSE RAISE EXCEPTION 'Invalid scoped identity' USING ERRCODE='22023'; END IF;
IF result IS NULL THEN RAISE EXCEPTION 'Unmapped People identity' USING ERRCODE='22023'; END IF; RETURN result; END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.member_slot(p_subsidiary uuid,p_id text) RETURNS text LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE result text; pid uuid; BEGIN pid:=orbit_core_adapter.people_id(p_subsidiary,p_id); SELECT 'm'||m.member_slot INTO result FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.people_id=pid; IF result IS NULL THEN RAISE EXCEPTION 'Unmapped member slot' USING ERRCODE='22023'; END IF; RETURN result; END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.canonical_workspace_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $f$
DECLARE p jsonb; c jsonb; customers jsonb:='[]'; collection text; records jsonb; fields text[];
BEGIN
IF EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_payload->'salesTargets')='array' THEN p_payload->'salesTargets' ELSE '[]'::jsonb END) e WHERE (SELECT count(*) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'allocations')='object' THEN e->'allocations' ELSE '{}'::jsonb END))<>(SELECT count(DISTINCT orbit_core_adapter.people_id(p_sid,key)) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'allocations')='object' THEN e->'allocations' ELSE '{}'::jsonb END))) THEN RAISE EXCEPTION 'Duplicate sales allocation identity' USING ERRCODE='22023'; END IF;
IF EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_payload->'activities')='array' THEN p_payload->'activities' ELSE '[]'::jsonb END) e WHERE (SELECT count(*) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planDate')='object' THEN e->'planDate' ELSE '{}'::jsonb END))<>(SELECT count(DISTINCT orbit_core_adapter.people_id(p_sid,key)) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planDate')='object' THEN e->'planDate' ELSE '{}'::jsonb END)) OR (SELECT count(*) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planOrder')='object' THEN e->'planOrder' ELSE '{}'::jsonb END))<>(SELECT count(DISTINCT orbit_core_adapter.people_id(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|'))) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planOrder')='object' THEN e->'planOrder' ELSE '{}'::jsonb END))) THEN RAISE EXCEPTION 'Duplicate activity planning identity' USING ERRCODE='22023'; END IF;
p:=orbit_core_adapter.canonical_activity_payload(p_sid,p_payload);
IF coalesce(p->>'activeUserId','')<>'' THEN p:=jsonb_set(p,'{activeUserId}',to_jsonb(orbit_core_adapter.people_id(p_sid,p->>'activeUserId'))); END IF;
FOR c IN SELECT value FROM jsonb_array_elements(p->'customers') LOOP
IF coalesce(c->>'relationshipOwner','')<>'' THEN c:=jsonb_set(c,'{relationshipOwner}',to_jsonb(orbit_core_adapter.people_id(p_sid,c->>'relationshipOwner'))); END IF;
customers:=customers||jsonb_build_array(c); END LOOP;
p:=jsonb_set(p,'{customers}',customers);
FOREACH collection IN ARRAY ARRAY['meetingAgenda','projects'] LOOP
IF jsonb_typeof(p->collection)='array' THEN
fields:=CASE collection WHEN 'meetingAgenda' THEN ARRAY['assignee','createdBy','updatedBy','archivedBy'] ELSE ARRAY['lead','createdBy','updatedBy','archivedBy'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->collection) WITH ORDINALITY z(e,ord);
p:=jsonb_set(p,ARRAY[collection],records);
END IF;
END LOOP;

IF jsonb_typeof(p->'notes')='array' THEN SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,e,ARRAY['userId']) ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->'notes') WITH ORDINALITY z(e,ord); p:=jsonb_set(p,'{notes}',records); END IF;
IF jsonb_typeof(p->'salesTargets')='array' THEN
 SELECT coalesce(jsonb_agg(CASE WHEN jsonb_typeof(e->'allocations')='object' THEN jsonb_set(e,'{allocations}',(SELECT coalesce(jsonb_object_agg(orbit_core_adapter.people_id(p_sid,key)::text,value),'{}'::jsonb) FROM jsonb_each(e->'allocations'))) ELSE e END ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->'salesTargets') WITH ORDINALITY z(e,ord); p:=jsonb_set(p,'{salesTargets}',records);
END IF;
IF jsonb_typeof(p->'privateDocuments')='array' THEN
 SELECT coalesce(jsonb_agg(CASE WHEN jsonb_typeof(e->'versions')='array' THEN jsonb_set(orbit_core_adapter.map_event(p_sid,e,ARRAY['createdBy','updatedBy','archivedBy']),'{versions}',(SELECT coalesce(jsonb_agg(orbit_core_adapter.map_event(p_sid,v,ARRAY['by']) ORDER BY vo),'[]'::jsonb) FROM jsonb_array_elements(e->'versions') WITH ORDINALITY vz(v,vo))) ELSE orbit_core_adapter.map_event(p_sid,e,ARRAY['createdBy','updatedBy','archivedBy']) END ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->'privateDocuments') WITH ORDINALITY z(e,ord); p:=jsonb_set(p,'{privateDocuments}',records);
END IF;
RETURN p;
END $f$;
CREATE OR REPLACE FUNCTION orbit_core_adapter.legacy_workspace_payload(p_sid uuid,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $f$
DECLARE p jsonb:=p_payload; a jsonb; m jsonb; c jsonb; activities jsonb:='[]'; members jsonb:='[]'; customers jsonb:='[]'; collection text; records jsonb; fields text[];
BEGIN
IF EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_payload->'salesTargets')='array' THEN p_payload->'salesTargets' ELSE '[]'::jsonb END) e WHERE (SELECT count(*) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'allocations')='object' THEN e->'allocations' ELSE '{}'::jsonb END))<>(SELECT count(DISTINCT orbit_core_adapter.member_slot(p_sid,key)) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'allocations')='object' THEN e->'allocations' ELSE '{}'::jsonb END))) THEN RAISE EXCEPTION 'Duplicate sales allocation identity' USING ERRCODE='22023'; END IF;
IF EXISTS(SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_payload->'activities')='array' THEN p_payload->'activities' ELSE '[]'::jsonb END) e WHERE (SELECT count(*) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planDate')='object' THEN e->'planDate' ELSE '{}'::jsonb END))<>(SELECT count(DISTINCT orbit_core_adapter.member_slot(p_sid,key)) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planDate')='object' THEN e->'planDate' ELSE '{}'::jsonb END)) OR (SELECT count(*) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planOrder')='object' THEN e->'planOrder' ELSE '{}'::jsonb END))<>(SELECT count(DISTINCT orbit_core_adapter.member_slot(p_sid,split_part(key,'|',1))::text||substr(key,strpos(key,'|'))) FROM jsonb_each(CASE WHEN jsonb_typeof(e->'planOrder')='object' THEN e->'planOrder' ELSE '{}'::jsonb END))) THEN RAISE EXCEPTION 'Duplicate activity planning identity' USING ERRCODE='22023'; END IF;
FOR m IN SELECT value FROM jsonb_array_elements(p->'members') LOOP members:=members||jsonb_build_array(m||jsonb_build_object('id',orbit_core_adapter.member_slot(p_sid,m->>'id'))); END LOOP;
FOR a IN SELECT value FROM jsonb_array_elements(p->'activities') LOOP activities:=activities||jsonb_build_array(orbit_core_adapter.activity_deep_legacy_identity(p_sid,a)); END LOOP;
FOR c IN SELECT value FROM jsonb_array_elements(p->'customers') LOOP IF coalesce(c->>'relationshipOwner','')<>'' THEN c:=jsonb_set(c,'{relationshipOwner}',to_jsonb(orbit_core_adapter.member_slot(p_sid,c->>'relationshipOwner'))); END IF; customers:=customers||jsonb_build_array(c); END LOOP;
IF coalesce(p->>'activeUserId','')<>'' THEN p:=jsonb_set(p,'{activeUserId}',to_jsonb(orbit_core_adapter.member_slot(p_sid,p->>'activeUserId'))); END IF;
p:=p||jsonb_build_object('members',members,'activities',activities,'customers',customers);
FOREACH collection IN ARRAY ARRAY['meetingAgenda','projects'] LOOP
IF jsonb_typeof(p->collection)='array' THEN
fields:=CASE collection WHEN 'meetingAgenda' THEN ARRAY['assignee','createdBy','updatedBy','archivedBy'] ELSE ARRAY['lead','createdBy','updatedBy','archivedBy'] END;
SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,fields) ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->collection) WITH ORDINALITY z(e,ord);
p:=jsonb_set(p,ARRAY[collection],records);
END IF;
END LOOP;

IF jsonb_typeof(p->'notes')='array' THEN SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,e,ARRAY['userId']) ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->'notes') WITH ORDINALITY z(e,ord); p:=jsonb_set(p,'{notes}',records); END IF;
IF jsonb_typeof(p->'salesTargets')='array' THEN
 SELECT coalesce(jsonb_agg(CASE WHEN jsonb_typeof(e->'allocations')='object' THEN jsonb_set(e,'{allocations}',(SELECT coalesce(jsonb_object_agg(orbit_core_adapter.member_slot(p_sid,key)::text,value),'{}'::jsonb) FROM jsonb_each(e->'allocations'))) ELSE e END ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->'salesTargets') WITH ORDINALITY z(e,ord); p:=jsonb_set(p,'{salesTargets}',records);
END IF;
IF jsonb_typeof(p->'privateDocuments')='array' THEN
 SELECT coalesce(jsonb_agg(CASE WHEN jsonb_typeof(e->'versions')='array' THEN jsonb_set(orbit_core_adapter.map_legacy_event(p_sid,e,ARRAY['createdBy','updatedBy','archivedBy']),'{versions}',(SELECT coalesce(jsonb_agg(orbit_core_adapter.map_legacy_event(p_sid,v,ARRAY['by']) ORDER BY vo),'[]'::jsonb) FROM jsonb_array_elements(e->'versions') WITH ORDINALITY vz(v,vo))) ELSE orbit_core_adapter.map_legacy_event(p_sid,e,ARRAY['createdBy','updatedBy','archivedBy']) END ORDER BY ord),'[]'::jsonb) INTO records FROM jsonb_array_elements(p->'privateDocuments') WITH ORDINALITY z(e,ord); p:=jsonb_set(p,'{privateDocuments}',records);
END IF;
RETURN p;
END $f$;

-- Physical People-ID cutover of active operational record storage; existing snapshots remain the legacy compatibility mirror until all writers are converted.
CREATE OR REPLACE FUNCTION orbit_core_adapter.read_canonical_workspace(p_sid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE r record; BEGIN
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_sid) THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
SELECT revision INTO STRICT r FROM orbit_tenant_internal.current_record_sets WHERE subsidiary_id=p_sid;
RETURN jsonb_build_object('subsidiary_id',p_sid,'revision',r.revision,'payload',orbit_tenant_internal.assemble_operational_payload_raw(p_sid));
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.activity_lease(p_subsidiary uuid, p_activity text, p_token uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor record; w record; a jsonb; l record; mid text; acquired boolean:=false;
BEGIN
 IF p_activity IS NULL OR length(p_activity) NOT BETWEEN 1 AND 200 OR p_token IS NULL OR p_action IS NULL OR p_action NOT IN ('acquire','renew','release','inspect') THEN RAISE EXCEPTION 'Invalid lease request' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.universal_people_actor(p_subsidiary);
 IF p_action='inspect' THEN
 SELECT r.revision,orbit_core_adapter.legacy_workspace_payload(r.subsidiary_id,orbit_tenant_internal.assemble_operational_payload_raw(r.subsidiary_id)) AS payload INTO w FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=p_subsidiary AND EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary);
 ELSE
 SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:=orbit_core_adapter.member_slot(p_subsidiary,actor.people_id::text);
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_action='release' THEN
 PERFORM 1 WHERE orbit_tenant_internal.release_edit_lease(p_subsidiary,p_activity,auth.uid(),p_token);
 RETURN jsonb_build_object('released',FOUND);END IF;
 SELECT x INTO a FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity;
 IF a IS NULL THEN RETURN jsonb_build_object('missing',true,'acquired',false,'locked',false); END IF;
 IF (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF p_action<>'inspect' AND (actor.persona='member' OR EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy')) AND mid IS DISTINCT FROM a->>'createdBy' AND mid IS DISTINCT FROM a->>'ownerId' AND mid IS DISTINCT FROM a->>'coLeadId' AND (mid IS DISTINCT FROM a->>'assignedBy' OR EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy')) THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 IF p_action='inspect' THEN
 SELECT * INTO l FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND expires_at>clock_timestamp();
 RETURN jsonb_build_object('acquired',coalesce(l.holder_uid=auth.uid() AND l.holder_people_id=actor.people_id AND l.tab_token=p_token,false),'locked',l.activity_id IS NOT NULL,'revision',w.revision,'activity',a,'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND i.people_id=l.holder_people_id AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END,'expires_at',l.expires_at,'lease_seconds',CASE WHEN l.activity_id IS NOT NULL THEN greatest(0,floor(extract(epoch FROM (l.expires_at-clock_timestamp())))) ELSE 0 END);
 END IF;
 IF p_action='acquire' THEN
 SELECT * INTO l FROM orbit_tenant_internal.mutate_edit_lease(p_subsidiary,p_activity,auth.uid(),substring(mid from 2)::smallint,p_token,'acquire');
 ELSE
 SELECT * INTO l FROM orbit_tenant_internal.mutate_edit_lease(p_subsidiary,p_activity,auth.uid(),substring(mid from 2)::smallint,p_token,'renew');
 END IF;
 acquired:=FOUND;
 IF NOT acquired THEN SELECT * INTO l FROM orbit_tenant_internal.activity_lease_read WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND expires_at>clock_timestamp();END IF;
 RETURN jsonb_build_object('acquired',acquired,'locked',l.activity_id IS NOT NULL,'revision',w.revision,'activity',a,
 'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND i.people_id=l.holder_people_id AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END,'expires_at',l.expires_at,'lease_seconds',CASE WHEN l.activity_id IS NOT NULL THEN greatest(0,floor(extract(epoch FROM (l.expires_at-clock_timestamp())))) ELSE 0 END);
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.assemble_operational_payload(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
SELECT CASE WHEN jsonb_typeof(p.payload->'members')='array' THEN jsonb_set(p.payload,'{members}',coalesce((
 SELECT jsonb_agg(CASE WHEN i.display_name IS NOT NULL THEN jsonb_set(x.item,'{name}',to_jsonb(i.display_name),true) ELSE x.item END ORDER BY x.ord)
 FROM jsonb_array_elements(p.payload->'members') WITH ORDINALITY x(item,ord)
 LEFT JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=p_subsidiary AND x.item->>'id'='m'||m.member_slot::text
 LEFT JOIN orbit_tenant_internal.identities i ON i.email=m.email
),'[]'::jsonb),false) ELSE p.payload END
FROM (SELECT CASE WHEN EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.status IN ('active','legacy')) THEN orbit_core_adapter.legacy_workspace_payload(p_subsidiary,orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary)) ELSE orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary) END payload) p
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.ensure_member_record()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE w record; mid text; colour text; mirror_revision bigint; actual_revision bigint; actual_payload jsonb;
BEGIN
IF NEW.member_slot IS NULL THEN RETURN NEW; END IF;
IF TG_OP='UPDATE' AND OLD.member_slot IS NOT NULL AND NEW.member_slot IS DISTINCT FROM OLD.member_slot THEN RAISE EXCEPTION 'Existing member slot cannot be reassigned' USING ERRCODE='42501'; END IF;
SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=NEW.subsidiary_id FOR UPDATE;
IF NOT FOUND THEN RETURN NEW; END IF;
mid:='m'||NEW.member_slot;
IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RETURN NEW; END IF;
SELECT revision INTO mirror_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=NEW.subsidiary_id FOR UPDATE;
IF NOT FOUND OR mirror_revision IS DISTINCT FROM w.revision OR orbit_tenant_internal.assemble_operational_payload_raw(NEW.subsidiary_id) IS DISTINCT FROM (CASE WHEN EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=NEW.subsidiary_id AND status IN ('legacy','active')) THEN orbit_core_adapter.canonical_workspace_payload(NEW.subsidiary_id,w.payload) ELSE w.payload END) THEN RAISE EXCEPTION 'ORBIT_RECORD_PAYLOAD_CONFLICT' USING ERRCODE='40001'; END IF;
colour:=(ARRAY['#7762D9','#E8954F','#26A99B','#DE6C95','#4E8DD7','#997257','#527B72','#8D6EA0'])[(NEW.member_slot-1)%8+1];
UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(w.payload,'{members}',w.payload->'members'||jsonb_build_array(jsonb_build_object('id',mid,'name','Member '||NEW.member_slot,'color',colour))),revision=w.revision+1,updated_at=now() WHERE subsidiary_id=NEW.subsidiary_id AND revision=w.revision;
IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
SELECT payload,revision INTO STRICT actual_payload,actual_revision FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=NEW.subsidiary_id;
SELECT revision INTO mirror_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=NEW.subsidiary_id;
IF NOT FOUND OR actual_revision IS DISTINCT FROM w.revision+1 OR mirror_revision IS DISTINCT FROM actual_revision OR orbit_tenant_internal.assemble_operational_payload_raw(NEW.subsidiary_id) IS DISTINCT FROM (CASE WHEN EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=NEW.subsidiary_id AND status IN ('legacy','active')) THEN orbit_core_adapter.canonical_workspace_payload(NEW.subsidiary_id,actual_payload) ELSE actual_payload END) THEN RAISE EXCEPTION 'ORBIT_PERSISTENCE_PARITY_MISMATCH' USING ERRCODE='40001'; END IF;
RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.lock_activity_workspace(p_subsidiary uuid)
 RETURNS TABLE(revision bigint, payload jsonb)
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE st text; locked_revision bigint; locked_payload jsonb; record_revision bigint; universal_payload jsonb;
BEGIN
SELECT s.status INTO st FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary;
IF st='legacy' AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND s.name='NexPipo') THEN
 SELECT w.revision,w.payload INTO locked_revision,locked_payload FROM public.orbit_workspace w WHERE w.id='main' FOR UPDATE OF w;
ELSIF st='active' THEN
 SELECT w.revision,w.payload INTO locked_revision,locked_payload FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=p_subsidiary AND w.activated_at IS NOT NULL FOR UPDATE OF w;
ELSE RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';
END IF;
IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
SELECT r.revision INTO record_revision FROM orbit_tenant_internal.record_sets r WHERE r.subsidiary_id=p_subsidiary FOR UPDATE OF r;
IF NOT FOUND OR record_revision IS DISTINCT FROM locked_revision THEN RAISE EXCEPTION 'ORBIT_RECORD_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
universal_payload:=orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary);
IF universal_payload IS DISTINCT FROM orbit_core_adapter.canonical_workspace_payload(p_subsidiary,locked_payload) THEN RAISE EXCEPTION 'ORBIT_RECORD_PAYLOAD_CONFLICT' USING ERRCODE='40001'; END IF;
RETURN QUERY SELECT record_revision,locked_payload;
END
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.persist_validated_workspace(p_subsidiary uuid, p_expected_revision bigint, p_payload jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE scope_status text; next_revision bigint; w record; persisted_payload jsonb; persisted_revision bigint; record_revision bigint;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 SELECT status INTO scope_status FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary;
 SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 IF w.revision IS DISTINCT FROM p_expected_revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
 IF orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary) IS DISTINCT FROM orbit_core_adapter.canonical_workspace_payload(p_subsidiary,w.payload) THEN RAISE EXCEPTION 'ORBIT_RECORD_PAYLOAD_CONFLICT' USING ERRCODE='40001'; END IF;
 IF scope_status='legacy' THEN
 UPDATE public.orbit_workspace SET payload=p_payload,revision=revision+1,updated_at=now(),updated_by=auth.uid()
 WHERE id='main' AND revision=p_expected_revision RETURNING revision INTO next_revision;
 SELECT payload,revision INTO STRICT persisted_payload,persisted_revision FROM public.orbit_workspace WHERE id='main';
 ELSIF scope_status='active' THEN
 PERFORM orbit_tenant_internal.validate_workspace_transition(w.payload,p_payload,w.revision,w.revision+1);
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=p_payload,revision=revision+1,updated_at=now()
 WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL AND revision=p_expected_revision RETURNING revision INTO next_revision;
 SELECT payload,revision INTO STRICT persisted_payload,persisted_revision FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL;
 ELSE RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501'; END IF;
 IF next_revision IS NULL THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001'; END IF;
 SELECT revision INTO record_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=p_subsidiary;
 IF NOT FOUND OR next_revision IS DISTINCT FROM p_expected_revision+1 OR persisted_revision IS DISTINCT FROM next_revision OR record_revision IS DISTINCT FROM next_revision OR orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary) IS DISTINCT FROM orbit_core_adapter.canonical_workspace_payload(p_subsidiary,persisted_payload) THEN
 RAISE EXCEPTION 'ORBIT_PERSISTENCE_PARITY_MISMATCH' USING ERRCODE='40001';
 END IF;
 RETURN next_revision;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.reset_unused_registration(p_subsidiary uuid, p_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
declare m orbit_tenant_internal.memberships%rowtype; r orbit_tenant_internal.onboarding_requests%rowtype; i orbit_tenant_internal.identities%rowtype; u auth.users%rowtype; mid text; actor text:=lower(auth.jwt()->>'email');
begin
 if auth.uid() is null or not exists(select 1 from auth.users a join orbit_tenant_internal.super_admins sa on sa.email=lower(a.email) join (select m.email,m.active as is_active,m.persona as role from orbit_tenant_internal.memberships m join orbit_tenant_internal.subsidiaries s on s.id=m.subsidiary_id where s.name='NexPipo') e on e.email=sa.email where a.id=auth.uid() and lower(a.email)=actor and a.email_confirmed_at is not null and e.is_active and e.role='admin') then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 if not exists(select 1 from orbit_tenant_internal.subsidiaries where id=p_subsidiary and status='active') or p_email=actor or exists(select 1 from orbit_tenant_internal.super_admins where email=p_email) then raise exception 'Protected account or unsupported workspace'; end if;
 select * into r from orbit_tenant_internal.onboarding_requests where subsidiary_id=p_subsidiary and email=p_email order by requested_at desc limit 1 for update;
 if not found then raise exception 'No registration to reset'; end if;
 select * into m from orbit_tenant_internal.memberships where subsidiary_id=p_subsidiary and email=p_email for update;
 if not found or m.executive_role is not null or m.member_slot is null then raise exception 'Protected assignment or invalid membership'; end if;
 select * into i from orbit_tenant_internal.identities where email=p_email for update;
 if not found or (i.auth_user_id is not null and i.auth_user_id<>r.auth_user_id) then raise exception 'Identity mismatch'; end if;
 select * into u from auth.users where id=r.auth_user_id and lower(email)=p_email for update;
 if not found or u.last_sign_in_at is not null or exists(select 1 from auth.sessions where user_id=u.id) then raise exception 'Account has been used or has changed. Suspend or remove workspace access instead.'; end if;
 if exists(select 1 from orbit_tenant_internal.memberships where email=p_email and subsidiary_id<>p_subsidiary) or exists(select 1 from orbit_tenant_internal.identities where auth_user_id=u.id and email<>p_email) then raise exception 'Shared account. Remove workspace access only.'; end if;
 if exists(select 1 from orbit_tenant_internal.onboarding_requests where email=p_email and (id<>r.id or auth_user_id<>u.id)) then raise exception 'Multiple registration records require review'; end if;
 if exists(select 1 from orbit_tenant_internal.audit a where lower(a.actor)=p_email) then raise exception 'Account has an operational audit history'; end if;
 mid:='m'||m.member_slot;
 perform 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary for update;
 if exists(select 1 from orbit_tenant_internal.workspace_snapshots where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.recovery_history_read where subsidiary_id=p_subsidiary and ((payload-'members')::text like '%'||to_jsonb(mid)::text||'%' or (payload-'members')::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.operational_records where subsidiary_id=p_subsidiary and collection<>'members' and (body::text like '%'||to_jsonb(mid)::text||'%' or body::text like '%'||to_jsonb(i.people_id::text)::text||'%' or body::text like '%'||u.id::text||'%'))
 or exists(select 1 from orbit_tenant_internal.cookie_ledger cl where (cl.subsidiary_id=p_subsidiary and cl.member_id=mid) or cl.actor=u.id)
 or exists(select 1 from orbit_tenant_internal.cookie_state where subsidiary_id=p_subsidiary and member_id=mid)
 or exists(select 1 from orbit_tenant_internal.intray_requests where (subsidiary_id=p_subsidiary and assigned_people_id=i.people_id) or created_by=u.id or retired_by=u.id or attention_recipient=u.id)
 or exists(select 1 from orbit_tenant_internal.document_uploads where uploader=u.id or (subsidiary_id=p_subsidiary and uploader_people_id=i.people_id))
 or exists(select 1 from orbit_tenant_internal.unified_capacity_baselines where subsidiary_id is not null and updated_by=u.id)
 or exists(select 1 from orbit_tenant_internal.activity_lease_read where holder_uid=u.id)
 or exists(select 1 from storage.objects where owner_id=u.id::text)
 then raise exception 'Member has work, storage or historical references. Remove workspace access only.'; end if;
 -- Preserve the roster slot and persona, so a fresh invitation can be issued.
 update orbit_tenant_internal.memberships set active=false where subsidiary_id=p_subsidiary and email=p_email;
 update orbit_tenant_internal.identities set auth_user_id=null,official_full_name=null where email=p_email;
 delete from orbit_tenant_internal.onboarding_invites where subsidiary_id=p_subsidiary and email=p_email;
 delete from orbit_tenant_internal.onboarding_requests where id=r.id;
 delete from auth.users where id=u.id and last_sign_in_at is null;
 if not found then raise exception 'Account changed during reset'; end if;
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor,'onboarding_reset',jsonb_build_object('subsidiary_id',p_subsidiary,'email',p_email,'request_id',r.id,'previous_status',r.status,'old_auth_user_id',u.id));
 return jsonb_build_object('saved',true,'registration_reset',true);
end
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_context(p_subsidiary uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE a record; me record; w record; roster jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 SELECT m.member_slot,m.persona INTO me FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
 WHERE m.subsidiary_id=p_subsidiary AND m.active AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email');
 IF me.member_slot IS NULL THEN RAISE EXCEPTION 'ORBIT_MEMBER_SLOT_UNAVAILABLE' USING ERRCODE='42501'; END IF;
 SELECT r.revision,orbit_core_adapter.legacy_workspace_payload(r.subsidiary_id,orbit_tenant_internal.assemble_operational_payload_raw(r.subsidiary_id)) AS payload INTO w FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=p_subsidiary;
 IF NOT FOUND OR w.payload IS NULL OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'='m'||me.member_slot) THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('member_slot',m.member_slot,'display_name',i.display_name,'role',m.persona) ORDER BY m.member_slot),'[]') INTO roster
 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
 WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.member_slot IS NOT NULL AND i.auth_user_id IS NOT NULL;
 RETURN jsonb_build_object('subsidiary_id',a.subsidiary_id,'name',a.name,'persona',a.persona,'executive_role',a.executive_role,'member_slot',me.member_slot,
 'revision',w.revision,'payload',orbit_tenant_internal.shared_ui_normalize(w.payload)-'privateDocuments','roster',roster);
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.sync_operational_records(p_subsidiary uuid, p_revision bigint, p_payload jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE arrays text[]; scalars jsonb; prior_revision bigint; active_scope boolean;
BEGIN
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR p_subsidiary IS NULL OR p_revision IS NULL THEN RAISE EXCEPTION 'Invalid operational record set';END IF;
 SELECT status IN ('active','legacy') INTO STRICT active_scope FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary;
 IF active_scope THEN p_payload:=orbit_core_adapter.canonical_workspace_payload(p_subsidiary,p_payload); END IF;
 SELECT revision INTO prior_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=p_subsidiary FOR UPDATE;
 IF FOUND AND p_revision < prior_revision THEN RAISE EXCEPTION 'ORBIT_RECORD_REVISION_REGRESSION' USING ERRCODE='40001'; END IF;
 IF prior_revision IS NOT NULL AND p_revision = prior_revision AND (CASE WHEN active_scope THEN orbit_core_adapter.canonical_workspace_payload(p_subsidiary,orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary)) ELSE orbit_tenant_internal.assemble_operational_payload_raw(p_subsidiary) END) IS DISTINCT FROM p_payload THEN RAISE EXCEPTION 'ORBIT_SAME_REVISION_PAYLOAD_CONFLICT' USING ERRCODE='40001'; END IF;
 SELECT coalesce(array_agg(e.key ORDER BY e.key) FILTER(WHERE jsonb_typeof(e.value)='array'),ARRAY[]::text[]),coalesce(jsonb_object_agg(e.key,e.value) FILTER(WHERE jsonb_typeof(e.value)<>'array'),'{}'::jsonb)
 INTO arrays,scalars FROM jsonb_each(p_payload) e;
 INSERT INTO orbit_tenant_internal.record_sets(subsidiary_id,revision,scalar_payload,array_keys) VALUES(p_subsidiary,p_revision,scalars,arrays)
 ON CONFLICT(subsidiary_id) DO UPDATE SET revision=EXCLUDED.revision,scalar_payload=EXCLUDED.scalar_payload,array_keys=EXCLUDED.array_keys;
 INSERT INTO orbit_tenant_internal.operational_records(subsidiary_id,collection,ordinal,record_id,body)
 SELECT p_subsidiary,e.key,x.ord,CASE WHEN jsonb_typeof(x.item)='object' THEN x.item->>'id' END,x.item
 FROM jsonb_each(p_payload) e CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(e.value)='array' THEN e.value ELSE '[]'::jsonb END) WITH ORDINALITY x(item,ord)
 ON CONFLICT(subsidiary_id,collection,ordinal) DO UPDATE SET record_id=EXCLUDED.record_id,body=EXCLUDED.body
 WHERE operational_records.body IS DISTINCT FROM EXCLUDED.body OR operational_records.record_id IS DISTINCT FROM EXCLUDED.record_id;
 DELETE FROM orbit_tenant_internal.operational_records r WHERE r.subsidiary_id=p_subsidiary AND
 (NOT(r.collection=ANY(arrays)) OR r.ordinal>jsonb_array_length(CASE WHEN jsonb_typeof(p_payload->r.collection)='array' THEN p_payload->r.collection ELSE '[]'::jsonb END));
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.update_people_profile(p_id uuid, p_full text, p_display text, p_mobile text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE oldrow orbit_tenant_internal.identities%rowtype; s record; w record; actual_payload jsonb; actual_revision bigint; mirror_revision bigint;
BEGIN
PERFORM orbit_tenant_internal.people_register();
IF length(trim(coalesce(p_full,''))) NOT BETWEEN 1 AND 160 OR length(trim(coalesce(p_display,''))) NOT BETWEEN 1 AND 80 OR length(coalesce(p_mobile,''))>40 THEN RAISE EXCEPTION 'Invalid profile details'; END IF;
SELECT * INTO oldrow FROM orbit_tenant_internal.identities WHERE people_id=p_id FOR UPDATE;
IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
UPDATE orbit_tenant_internal.identities SET official_full_name=trim(p_full),display_name=trim(p_display),mobile_number=nullif(trim(p_mobile),'') WHERE people_id=p_id;
IF oldrow.display_name IS DISTINCT FROM trim(p_display) THEN
FOR s IN SELECT DISTINCT x.id,x.status FROM orbit_tenant_internal.subsidiaries x JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=x.id WHERE m.email=oldrow.email AND ((x.status='active' AND m.active AND EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots z WHERE z.subsidiary_id=x.id AND z.activated_at IS NOT NULL)) OR (x.status='legacy' AND x.name='NexPipo')) ORDER BY x.id LOOP
SELECT * INTO STRICT w FROM orbit_tenant_internal.lock_activity_workspace(s.id);
IF orbit_tenant_internal.assemble_operational_payload_raw(s.id) IS DISTINCT FROM orbit_core_adapter.canonical_workspace_payload(s.id,w.payload) THEN RAISE EXCEPTION 'ORBIT_RECORD_PAYLOAD_CONFLICT' USING ERRCODE='40001'; END IF;
IF s.status='legacy' THEN
UPDATE public.orbit_workspace SET payload=payload,revision=revision+1,updated_at=now() WHERE id='main' AND revision=w.revision;
SELECT payload,revision INTO STRICT actual_payload,actual_revision FROM public.orbit_workspace WHERE id='main';
ELSE
UPDATE orbit_tenant_internal.workspace_snapshots SET revision=revision+1,updated_at=now() WHERE subsidiary_id=s.id AND activated_at IS NOT NULL AND revision=w.revision;
SELECT payload,revision INTO STRICT actual_payload,actual_revision FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=s.id AND activated_at IS NOT NULL;
END IF;
SELECT revision INTO mirror_revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=s.id;
IF NOT FOUND OR actual_revision IS DISTINCT FROM w.revision+1 OR mirror_revision IS DISTINCT FROM actual_revision OR orbit_tenant_internal.assemble_operational_payload_raw(s.id) IS DISTINCT FROM orbit_core_adapter.canonical_workspace_payload(s.id,actual_payload) THEN RAISE EXCEPTION 'ORBIT_PERSISTENCE_PARITY_MISMATCH' USING ERRCODE='40001'; END IF;
END LOOP;
END IF;
PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'people_profile_update',jsonb_build_object('people_id',p_id,'email',oldrow.email));
RETURN jsonb_build_object('saved',true);
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_intelligent_nudge_candidates_v1()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
with scope as (select distinct w.subsidiary_id from orbit_tenant_internal.authorized_workspaces() w where auth.uid() is not null and w.persona='admin' and orbit_tenant_internal.has_assigned_authority(w.subsidiary_id,'foreward') and orbit_tenant_internal.has_assigned_authority(w.subsidiary_id,'executive_nudge')),
candidates as (select r.subsidiary_id,r.record_id activity_id,r.body->>'title' title,r.body->>'date' due_date,r.body->>'priority' priority,coalesce(nullif(r.body->>'ownerId',''),r.body->>'createdBy') recipient,r.body from orbit_tenant_internal.operational_records r join scope s using(subsidiary_id) where r.collection='activities' and r.body->>'status' in ('Planned','In progress') and coalesce(r.body->>'stage','') !~* '^(done|completed?|closed|cancelled|canceled|archived)$' and r.body->>'date' ~ '^\d{4}-\d{2}-\d{2}$' and r.body->>'date'<(now() at time zone 'Asia/Kuala_Lumpur')::date::text)
select coalesce(jsonb_agg(to_jsonb(e) order by case when priority='Critical' then 0 else 1 end,due_date,activity_id),'[]'::jsonb) from (select c.subsidiary_id,c.activity_id,c.title,c.due_date,c.priority,i.people_id recipient_people_id,not orbit_tenant_internal.nudge_standard_blocked(c.body->'nudges',c.recipient,now()) standard_available from candidates c join orbit_tenant_internal.memberships m on m.subsidiary_id=c.subsidiary_id and m.people_id::text=c.recipient and m.active join orbit_tenant_internal.identities i using(email) where i.people_id is not null and orbit_tenant_internal.nudge_recipient_eligible(c.body,c.recipient)) e;
$function$
;
DO $record_cutover$ DECLARE s record; w record; canon jsonb; BEGIN
FOR s IN SELECT id,status FROM orbit_tenant_internal.subsidiaries WHERE status IN ('legacy','active') ORDER BY id LOOP
 IF s.status='legacy' THEN SELECT revision,payload INTO STRICT w FROM public.orbit_workspace WHERE id='main' FOR UPDATE; ELSE SELECT revision,payload INTO STRICT w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=s.id AND activated_at IS NOT NULL FOR UPDATE; END IF;
 canon:=orbit_core_adapter.canonical_workspace_payload(s.id,w.payload);
 IF orbit_core_adapter.legacy_workspace_payload(s.id,canon) IS DISTINCT FROM w.payload THEN RAISE EXCEPTION 'Canonical storage cutover roundtrip failed'; END IF;
 PERFORM orbit_tenant_internal.sync_operational_records(s.id,w.revision,canon);
 IF orbit_tenant_internal.assemble_operational_payload_raw(s.id) IS DISTINCT FROM canon OR (SELECT revision FROM orbit_tenant_internal.record_sets WHERE subsidiary_id=s.id) IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'Physical canonical record cutover failed'; END IF;
END LOOP; END $record_cutover$;
