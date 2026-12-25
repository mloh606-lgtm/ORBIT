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
 n:=orbit_tenant_internal.persist_validated_workspace(p_subsidiary,w.revision,w.payload);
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
 new_revision:=orbit_tenant_internal.persist_validated_workspace(p_subsidiary,w.revision,nextp);
 PERFORM 1 WHERE orbit_tenant_internal.record_subsidiary_audit(actor.email,'shared_ui_write',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',new_revision));
 RETURN new_revision;
END $function$
;