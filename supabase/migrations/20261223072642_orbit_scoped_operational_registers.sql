-- Shared subsidiary-tagged registers, no new operational tables or legacy changes.
-- Record leases reuse the private lease table with a collection-qualified key.
CREATE FUNCTION orbit_tenant_internal.register_command(p_subsidiary uuid,p_revision bigint,p_collection text,p_id text,p_token uuid,p_action text,p_fields jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; a jsonb; pos bigint; mid text; k text; l orbit_tenant_internal.activity_leases%ROWTYPE; acquired boolean; n bigint; new_id text; title text; assignee text; date_value text; end_value text; body jsonb; elevated boolean;
BEGIN
 IF p_collection IS NULL OR p_collection NOT IN ('meetingAgenda','projects','documentReferences') OR p_action IS NULL OR p_action NOT IN ('create','acquire','renew','release','save','archive') OR p_fields IS NULL OR jsonb_typeof(p_fields)<>'object' THEN RAISE EXCEPTION 'Invalid register command' USING ERRCODE='22023';END IF;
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
   DELETE FROM orbit_tenant_internal.activity_leases WHERE subsidiary_id=p_subsidiary AND activity_id=k AND holder_uid=auth.uid() AND tab_token=p_token;
   RETURN jsonb_build_object('released',FOUND);
  END IF;
  IF a->>'status'='Archived' THEN RAISE EXCEPTION 'Archived record' USING ERRCODE='42501';END IF;
  IF p_action IN ('acquire','renew') THEN
   IF p_action='acquire' THEN
    INSERT INTO orbit_tenant_internal.activity_leases VALUES(p_subsidiary,k,auth.uid(),actor.member_slot,p_token,clock_timestamp()+interval '90 seconds')
    ON CONFLICT(subsidiary_id,activity_id) DO UPDATE SET holder_uid=EXCLUDED.holder_uid,holder_slot=EXCLUDED.holder_slot,tab_token=EXCLUDED.tab_token,expires_at=EXCLUDED.expires_at
    WHERE activity_leases.expires_at<=clock_timestamp() OR (activity_leases.holder_uid=auth.uid() AND activity_leases.holder_slot=actor.member_slot AND activity_leases.tab_token=p_token) RETURNING * INTO l;
   ELSE
    UPDATE orbit_tenant_internal.activity_leases SET expires_at=clock_timestamp()+interval '90 seconds' WHERE subsidiary_id=p_subsidiary AND activity_id=k AND holder_uid=auth.uid() AND holder_slot=actor.member_slot AND tab_token=p_token AND expires_at>clock_timestamp() RETURNING * INTO l;
   END IF;
   acquired:=FOUND;
   IF NOT acquired THEN SELECT * INTO l FROM orbit_tenant_internal.activity_leases WHERE subsidiary_id=p_subsidiary AND activity_id=k AND expires_at>clock_timestamp();END IF;
   RETURN jsonb_build_object('acquired',acquired,'revision',w.revision,'record',a,'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.member_slot=l.holder_slot AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END);
  END IF;
  IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_leases t WHERE t.subsidiary_id=p_subsidiary AND t.activity_id=k AND t.holder_uid=auth.uid() AND t.holder_slot=actor.member_slot AND t.tab_token=p_token AND t.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_REQUIRED' USING ERRCODE='42501';END IF;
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
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=w.payload,revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO n;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'register_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'collection',p_collection,'record_id',new_id,'revision',n));
 IF k IS NOT NULL THEN DELETE FROM orbit_tenant_internal.activity_leases WHERE subsidiary_id=p_subsidiary AND activity_id=k AND holder_uid=auth.uid() AND tab_token=p_token;END IF;
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'record_id',new_id,'revision',n);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.register_command(uuid,bigint,text,text,uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.register_command(uuid,bigint,text,text,uuid,text,jsonb) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_register_v1(p_subsidiary uuid,p_revision bigint,p_collection text,p_id text,p_token uuid,p_action text,p_fields jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.register_command(p_subsidiary,p_revision,p_collection,p_id,p_token,p_action,p_fields)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_register_v1(uuid,bigint,text,text,uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_register_v1(uuid,bigint,text,text,uuid,text,jsonb) TO authenticated;
-- Link an activity to a project within the same scoped snapshot, without touching choreography.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.lifecycle(p_subsidiary uuid,p_expected_revision bigint,p_activity text,p_token uuid,p_action text,p_patch jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; a jsonb; pos bigint; mid text; elevated boolean; creator boolean; owner boolean; closed boolean; event jsonb; new_owner text; new_revision bigint; stage text; events jsonb; ev jsonb; target text;
BEGIN
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_expected_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 IF p_patch IS NULL OR jsonb_typeof(p_patch)<>'object' OR p_action IS NULL THEN RAISE EXCEPTION 'Invalid activity command' USING ERRCODE='22023';END IF;
 SELECT x.item,x.ord INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=p_activity;
 IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_leases l WHERE l.subsidiary_id=p_subsidiary AND l.activity_id=p_activity AND l.holder_uid=auth.uid() AND l.holder_slot=actor.member_slot AND l.tab_token=p_token AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_REQUIRED' USING ERRCODE='42501';END IF;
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
 ELSIF p_action='assign' AND (creator OR elevated) AND NOT closed THEN
 IF p_patch-ARRAY['ownerId']<>'{}' OR jsonb_typeof(p_patch->'ownerId') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Invalid assignment' USING ERRCODE='22023';END IF;
 new_owner:=p_patch->>'ownerId';
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=new_owner FOR SHARE OF m,i) OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=new_owner) THEN RAISE EXCEPTION 'ORBIT_ASSIGNMENT_DENIED' USING ERRCODE='42501';END IF;
 a:=a||jsonb_build_object('ownerId',new_owner,'assignedBy',mid);
 ELSIF p_action='progress' AND (owner OR mid IS NOT DISTINCT FROM a->>'coLeadId' OR elevated) AND NOT closed THEN
 stage:=p_patch->>'stage';IF p_patch-ARRAY['stage']<>'{}' OR stage IS NULL OR stage NOT IN ('To do','In progress','Review') THEN RAISE EXCEPTION 'Invalid stage' USING ERRCODE='22023';END IF;
 a:=a||jsonb_build_object('stage',stage,'status',CASE WHEN stage='To do' THEN 'Planned' ELSE 'In progress' END,'progress',CASE stage WHEN 'To do' THEN 0 WHEN 'In progress' THEN 50 ELSE 90 END);
 ELSIF p_action='complete' AND owner AND NOT closed THEN
 IF p_patch-ARRAY['note']<>'{}' OR (p_patch?'note' AND (jsonb_typeof(p_patch->'note')<>'string' OR length(p_patch->>'note')>500)) THEN RAISE EXCEPTION 'Invalid completion note' USING ERRCODE='22023';END IF;
 target:=coalesce(nullif(a->>'assignedBy',''),a->>'createdBy');
 event:=jsonb_build_object('id',gen_random_uuid(),'by',mid,'to',target,'at',clock_timestamp(),'note',coalesce(p_patch->>'note',''),'seen',false);
 a:=a||jsonb_build_object('stage','Done','status','Done','progress',100,'completion',event,'completionHistory',coalesce(a->'completionHistory','[]')||jsonb_build_array(event));
 ELSIF p_action='reopen' AND (creator OR owner OR elevated) AND (a->>'status' IN ('Done','Cancelled') OR a->>'stage' IN ('Done','Cancelled')) THEN
 IF p_patch<>'{}' THEN RAISE EXCEPTION 'Invalid reopen fields' USING ERRCODE='22023';END IF;
 a:=(a-'completion')||jsonb_build_object('stage','To do','status','Planned','progress',0,'reopenHistory',coalesce(a->'reopenHistory','[]')||jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'by',mid,'at',clock_timestamp())));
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
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(w.payload,ARRAY['activities',(pos-1)::text],a,false),revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO new_revision;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'activity_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision));
 DELETE FROM orbit_tenant_internal.activity_leases WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND holder_uid=auth.uid() AND tab_token=p_token;
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',p_activity,'revision',new_revision);
END $$;
