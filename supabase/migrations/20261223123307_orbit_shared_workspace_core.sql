-- Explicit-subsidiary core contract for the existing ORBIT shell.
-- Keep the legacy API and its policies intact for deployed NexPipo clients.
-- No activation, identity or executive appointment changes.
ALTER TABLE orbit_tenant_internal.memberships DROP CONSTRAINT memberships_member_slot_check;
ALTER TABLE orbit_tenant_internal.memberships ADD CONSTRAINT memberships_member_slot_check CHECK (member_slot > 0);

-- Append a durable member record for a newly bound high slot. Never reuse or
-- renumber a slot; previous activity references and roster history stay valid.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.ensure_member_record()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE w record; mid text; colour text;
BEGIN
 IF NEW.member_slot IS NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.member_slot IS NOT NULL AND NEW.member_slot IS DISTINCT FROM OLD.member_slot THEN
   RAISE EXCEPTION 'Existing member slot cannot be reassigned' USING ERRCODE='42501';
 END IF;
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=NEW.subsidiary_id FOR UPDATE;
 IF NOT FOUND THEN RETURN NEW; END IF;
 mid:='m'||NEW.member_slot;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RETURN NEW; END IF;
 colour:=(ARRAY['#7762D9','#E8954F','#26A99B','#DE6C95','#4E8DD7','#997257','#527B72','#8D6EA0'])[(NEW.member_slot-1)%8+1];
 UPDATE orbit_tenant_internal.workspace_snapshots SET
 payload=jsonb_set(w.payload,'{members}',w.payload->'members'||jsonb_build_array(jsonb_build_object('id',mid,'name','Member '||NEW.member_slot,'color',colour))),
 revision=w.revision+1,updated_at=now() WHERE subsidiary_id=NEW.subsidiary_id;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.ensure_member_record() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_scope_member_record AFTER INSERT OR UPDATE OF member_slot ON orbit_tenant_internal.memberships
FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.ensure_member_record();

CREATE OR REPLACE FUNCTION orbit_tenant_internal.setup_kit(p_action text, p_subsidiary uuid, p_revision bigint DEFAULT NULL::bigint, p_step integer DEFAULT NULL::integer, p_note text DEFAULT NULL::text, p_member_email text DEFAULT NULL::text, p_slot integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE actor text:=lower(auth.jwt()->>'email'); s record; d record; gate jsonb; actual_uid uuid; member_row record;
BEGIN
 gate:=orbit_tenant_internal.registry('list','{}');
 IF gate->>'can_manage' IS DISTINCT FROM 'true' OR NOT EXISTS(SELECT 1 FROM auth.users u WHERE u.id=auth.uid() AND lower(u.email)=actor AND u.email_confirmed_at IS NOT NULL) THEN RAISE EXCEPTION 'Super Admin access required' USING ERRCODE='42501';END IF;
 SELECT id,name,status INTO s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Subsidiary not found' USING ERRCODE='42501';END IF;
 IF p_action='save' AND s.status='draft' THEN
 IF p_step IS NULL OR p_step NOT BETWEEN 1 AND 8 OR p_note IS NULL OR length(p_note)>4000 THEN RAISE EXCEPTION 'Invalid setup step' USING ERRCODE='22023';END IF;
 INSERT INTO orbit_tenant_internal.setup_drafts(subsidiary_id) VALUES(s.id) ON CONFLICT DO NOTHING;
 UPDATE orbit_tenant_internal.setup_drafts SET answers=jsonb_set(answers,ARRAY[p_step::text],to_jsonb(p_note),true),step=p_step,revision=revision+1,updated_at=now() WHERE subsidiary_id=s.id AND revision=p_revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SETUP_CONFLICT' USING ERRCODE='40001';END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'setup_step_saved',jsonb_build_object('subsidiary_id',s.id,'step',p_step));
 ELSIF p_action='bind' AND s.status='draft' THEN
 IF p_slot IS NULL OR p_slot NOT BETWEEN 1 AND 32767 THEN RAISE EXCEPTION 'Invalid member slot' USING ERRCODE='22023';END IF;
 SELECT i.auth_user_id,m.member_slot,i.email INTO member_row FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=s.id AND m.email=lower(btrim(p_member_email)) AND m.active FOR UPDATE OF m,i;
 IF NOT FOUND THEN RAISE EXCEPTION 'Save active draft membership first' USING ERRCODE='42501';END IF;
 SELECT u.id INTO actual_uid FROM auth.users u WHERE lower(u.email)=member_row.email AND u.email_confirmed_at IS NOT NULL;
 IF actual_uid IS NULL OR (member_row.auth_user_id IS NOT NULL AND member_row.auth_user_id<>actual_uid) OR (member_row.member_slot IS NOT NULL AND member_row.member_slot<>p_slot) THEN RAISE EXCEPTION 'Verified identity required; existing slot cannot be reassigned' USING ERRCODE='42501';END IF;
 UPDATE orbit_tenant_internal.identities SET auth_user_id=actual_uid WHERE email=member_row.email;
 UPDATE orbit_tenant_internal.memberships SET member_slot=p_slot WHERE subsidiary_id=s.id AND email=member_row.email;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'draft_member_bound',jsonb_build_object('subsidiary_id',s.id,'email',member_row.email,'slot',p_slot));
 ELSIF p_action IS DISTINCT FROM 'get' THEN RAISE EXCEPTION 'Setup action unavailable; activation is gated' USING ERRCODE='42501';END IF;
 SELECT revision,step,answers INTO d FROM orbit_tenant_internal.setup_drafts WHERE subsidiary_id=s.id;
 RETURN jsonb_build_object('subsidiary_id',s.id,'status',s.status,'name',s.name,'revision',coalesce(d.revision,0),'step',coalesce(d.step,1),'answers',coalesce(d.answers,'{}'::jsonb),
 'members',(SELECT coalesce(jsonb_agg(jsonb_build_object('email',m.email,'display_name',i.display_name,'persona',m.persona,'executive_role',m.executive_role,'active',m.active,'slot',m.member_slot,'verified',i.auth_user_id IS NOT NULL) ORDER BY i.display_name),'[]') FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=s.id),
 'activation_allowed',false,'blocks',jsonb_build_array('Full operational isolation and regression acceptance pending','Juliana visual/usability acceptance pending','Explicit activation approval pending'));
END $function$;

-- A single explicitly scoped read contract. Legacy data remains protected by
-- its existing allowlist/RPCs behind the same explicit selected-workspace contract.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_context(p_subsidiary uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE a record; me record; w record; roster jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 IF a.status='legacy' THEN
  SELECT x.member_slot,x.role INTO me FROM public.orbit_allowed_emails x WHERE x.email=lower(auth.jwt()->>'email') AND x.is_active;
  SELECT revision,payload INTO w FROM public.orbit_workspace WHERE id='main';
  IF me.member_slot IS NULL OR w.payload IS NULL THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('member_slot',x.member_slot,'display_name',x.display_name,'role',x.role) ORDER BY x.member_slot),'[]') INTO roster FROM public.orbit_allowed_emails x WHERE x.is_active;
  RETURN jsonb_build_object('subsidiary_id',a.subsidiary_id,'name',a.name,'persona',a.persona,'executive_role',a.executive_role,'member_slot',me.member_slot,'revision',w.revision,'payload',w.payload,'roster',roster);
 END IF;
 SELECT m.member_slot,m.persona INTO me FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
 WHERE m.subsidiary_id=p_subsidiary AND m.active AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email');
 IF me.member_slot IS NULL THEN RAISE EXCEPTION 'ORBIT_MEMBER_SLOT_UNAVAILABLE' USING ERRCODE='42501'; END IF;
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'='m'||me.member_slot) THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('member_slot',m.member_slot,'display_name',i.display_name,'role',m.persona) ORDER BY m.member_slot),'[]') INTO roster
 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
 WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.member_slot IS NOT NULL AND i.auth_user_id IS NOT NULL;
 RETURN jsonb_build_object('subsidiary_id',a.subsidiary_id,'name',a.name,'persona',a.persona,'executive_role',a.executive_role,'member_slot',me.member_slot,
 'revision',w.revision,'payload',orbit_tenant_internal.shared_ui_normalize(w.payload),'roster',roster);
END $$;

-- Match the existing UI's harmless derived defaults without rewriting historic
-- records during a read. Unknown fields and every register are kept intact.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_normalize(p jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT jsonb_set(p||jsonb_build_object('activeUserId','m1','isSample',false,'sprints',coalesce(p->'sprints','[]')),
 '{activities}',coalesce((SELECT jsonb_agg(a || jsonb_build_object(
 'stage', st, 'status', CASE WHEN st='Done' THEN 'Done' WHEN st='Cancelled' THEN 'Cancelled' WHEN st IN ('In progress','Review') THEN 'In progress' ELSE 'Planned' END,
 'startDate',CASE WHEN coalesce(a->>'startDate','') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' AND a->>'startDate'<=a->>'date' THEN a->>'startDate' ELSE a->>'date' END,
 'priority',CASE WHEN a->>'priority' IN ('Low','Normal','High','Critical') THEN a->>'priority' ELSE 'Normal' END,
 'storyPoints',CASE WHEN jsonb_typeof(a->'storyPoints')='number' THEN greatest(0,least(100,(a->>'storyPoints')::numeric)) ELSE 0 END,
 'progress',CASE WHEN st='Done' THEN 100 WHEN jsonb_typeof(a->'progress')='number' THEN greatest(0,least(100,(a->>'progress')::numeric)) ELSE CASE st WHEN 'To do' THEN 10 WHEN 'In progress' THEN 50 WHEN 'Review' THEN 85 ELSE 0 END END,
 'blocked',coalesce(a->'blocked'='true'::jsonb,false),
 'sprintId',CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p->'sprints','[]')) x WHERE x->>'id'=a->>'sprintId') THEN a->>'sprintId' ELSE '' END,
 'dependsOn',CASE WHEN EXISTS(SELECT 1 FROM jsonb_array_elements(p->'activities') x WHERE x->>'id'=a->>'dependsOn' AND x->>'id'<>a->>'id') THEN a->>'dependsOn' ELSE '' END
 ) ORDER BY ord) FROM jsonb_array_elements(p->'activities') WITH ORDINALITY t(a,ord)
 CROSS JOIN LATERAL (SELECT CASE WHEN a->>'status'='Done' OR a->>'stage'='Done' THEN 'Done' WHEN a->>'stage' IN ('Backlog','To do','In progress','Review','Cancelled') THEN a->>'stage' WHEN a->>'status'='Cancelled' THEN 'Cancelled' WHEN a->>'status'='In progress' THEN 'In progress' ELSE 'To do' END st) s),'[]'))
$$;

CREATE OR REPLACE FUNCTION public.orbit_shared_ui_context_v2(p_subsidiary uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path TO '' AS $$
 SELECT orbit_tenant_internal.shared_ui_context(p_subsidiary)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_context(uuid),public.orbit_shared_ui_context_v2(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_context(uuid),public.orbit_shared_ui_context_v2(uuid) TO authenticated;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_normalize(jsonb) FROM PUBLIC,anon,authenticated;

-- Shared UI edit lease includes read-only inspection. Acquiring/renewing and
-- releasing use the existing scoped lease implementation and tab token.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_lease(p_subsidiary uuid,p_activity text,p_token uuid,p_action text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE c jsonb; r jsonb; l record;
BEGIN
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='legacy') THEN
  RETURN public.orbit_activity_edit_lease(p_activity,p_token,p_action);
 END IF;
 IF p_action='inspect' THEN
   c:=orbit_tenant_internal.shared_ui_context(p_subsidiary);
   IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(c->'payload'->'activities') x WHERE x->>'id'=p_activity) THEN RETURN jsonb_build_object('missing',true,'revision',c->'revision'); END IF;
   SELECT x.expires_at,x.holder_slot INTO l FROM orbit_tenant_internal.activity_leases x WHERE x.subsidiary_id=p_subsidiary AND x.activity_id=p_activity AND x.expires_at>clock_timestamp();
   RETURN jsonb_build_object('locked',FOUND,'revision',c->'revision','editor',coalesce((SELECT x->>'display_name' FROM jsonb_array_elements(c->'roster') x WHERE (x->>'member_slot')::int=l.holder_slot),'Another team member'));
 END IF;
 r:=orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,p_token,p_action);
 RETURN r||jsonb_build_object('lease_seconds',90);
END $$;
CREATE OR REPLACE FUNCTION public.orbit_shared_ui_lease_v2(p_subsidiary uuid,p_activity text,p_token uuid,p_action text)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$
 SELECT orbit_tenant_internal.shared_ui_lease(p_subsidiary,p_activity,p_token,p_action)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_lease(uuid,text,uuid,text),public.orbit_shared_ui_lease_v2(uuid,text,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_lease(uuid,text,uuid,text),public.orbit_shared_ui_lease_v2(uuid,text,uuid,text) TO authenticated;

-- The UI uses optimistic revisions as before, but a scoped writer cannot
-- overwrite tenant-owned metadata, roster, document, agenda, or update events.
-- Server validates the actual delta against the current record, not a client
-- claim of what was edited.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_write(p_subsidiary uuid,p_expected_revision bigint,p_payload jsonb,p_edit_activity text DEFAULT NULL,p_edit_token uuid DEFAULT NULL)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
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
 oldp:=orbit_tenant_internal.shared_ui_normalize(w.payload); nextp:=p_payload;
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
       IF key='reopenHistory' AND (NOT creator OR is_open OR ev->>'completionId' IS DISTINCT FROM coalesce(prev->'completion'->>'id','')) THEN RAISE EXCEPTION 'Only the creator may reopen a completed activity' USING ERRCODE='42501'; END IF;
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
      ov:=prev->'completion'; nv:=nxt->'completion';
      IF ov IS NULL OR nv IS NULL OR mid NOT IN (coalesce(ov->>'to',''),coalesce(prev->>'createdBy','')) OR nv-ARRAY['seen','ackBy'] IS DISTINCT FROM ov-ARRAY['seen','ackBy'] OR (nv->'seen' IS DISTINCT FROM ov->'seen' AND (ov->>'to'<>mid OR nv->'seen'<>'true')) OR NOT coalesce(nv->'ackBy','[]') @> coalesce(ov->'ackBy','[]') OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(coalesce(nv->'ackBy','[]')) x WHERE x<>mid AND NOT coalesce(ov->'ackBy','[]')?x) THEN RAISE EXCEPTION 'Completion acknowledgement denied' USING ERRCODE='42501'; END IF;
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
    IF p_edit_activity IS DISTINCT FROM aid OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.activity_leases l WHERE l.subsidiary_id=p_subsidiary AND l.activity_id=aid AND l.holder_uid=auth.uid() AND l.holder_slot=actor.member_slot AND l.tab_token=p_edit_token AND l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: An active editing lease is required' USING ERRCODE='42501'; END IF;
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
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=nextp,revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO new_revision;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'shared_ui_write',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',new_revision));
 RETURN new_revision;
END $$;
CREATE OR REPLACE FUNCTION public.orbit_shared_ui_write_v2(p_subsidiary uuid,p_expected_revision bigint,p_payload jsonb,p_edit_activity text DEFAULT NULL,p_edit_token uuid DEFAULT NULL)
RETURNS bigint LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$
 SELECT orbit_tenant_internal.shared_ui_write(p_subsidiary,p_expected_revision,p_payload,p_edit_activity,p_edit_token)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_write(uuid,bigint,jsonb,text,uuid),public.orbit_shared_ui_write_v2(uuid,bigint,jsonb,text,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_write(uuid,bigint,jsonb,text,uuid),public.orbit_shared_ui_write_v2(uuid,bigint,jsonb,text,uuid) TO authenticated;

-- The full activity dialog consumes this shared timeline shape. New scoped
-- messages are idempotent and remain in the same activity's tagged record.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_activity(p_subsidiary uuid,p_action text,p_activity text DEFAULT NULL,p_request uuid DEFAULT NULL,p_kind text DEFAULT NULL,p_body text DEFAULT NULL,p_offset integer DEFAULT 0,p_event uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
DECLARE c jsonb; w record; actor record; mid text; a jsonb; ev jsonb; events jsonb; receipt jsonb; rs jsonb; result jsonb:='[]'; pos integer; found_at integer; recipients text[]; recipient text; acked boolean; name text;
BEGIN
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='legacy') THEN
  IF p_action='feed' THEN RETURN public.orbit_activity_feed(p_activity,p_offset);
  ELSIF p_action='update' THEN RETURN to_jsonb(public.orbit_activity_update(p_activity,p_kind,p_body,p_request));
  ELSIF p_action='ack' THEN RETURN to_jsonb(public.orbit_activity_ack(p_event));
  ELSE RAISE EXCEPTION 'Unknown activity operation';END IF;
 END IF;
 c:=orbit_tenant_internal.shared_ui_context(p_subsidiary);mid:='m'||(c->>'member_slot');
 IF p_action='feed' THEN
  IF p_offset IS NULL OR p_offset<0 OR p_offset>100000 THEN RAISE EXCEPTION 'Invalid feed offset';END IF;
  FOR a IN SELECT x FROM jsonb_array_elements(c->'payload'->'activities') x WHERE (p_activity IS NULL OR x->>'id'=p_activity) AND mid IN (coalesce(x->>'createdBy',''),coalesce(x->>'ownerId',''),coalesce(x->>'coLeadId','')) LOOP
   FOR ev IN SELECT x FROM jsonb_array_elements(coalesce(a->'activityUpdates','[]')) x LOOP
    rs:=coalesce(ev->'receipts',CASE WHEN coalesce(ev->>'to','')<>'' THEN jsonb_build_array(jsonb_build_object('member_id',ev->>'to','acknowledged_at',CASE WHEN ev->>'acknowledged'='true' THEN ev->>'ackAt' END)) ELSE '[]'::jsonb END);
    SELECT coalesce(jsonb_agg(x||jsonb_build_object('name',coalesce((SELECT y->>'display_name' FROM jsonb_array_elements(c->'roster') y WHERE 'm'||(y->>'member_slot')=x->>'member_id'),'Former member'))),'[]') INTO rs FROM jsonb_array_elements(rs) x;
    acked:=EXISTS(SELECT 1 FROM jsonb_array_elements(rs) x WHERE x->>'member_id'=mid AND x->>'acknowledged_at' IS NULL);
    IF p_activity IS NULL AND NOT acked THEN CONTINUE;END IF;
    SELECT x->>'display_name' INTO name FROM jsonb_array_elements(c->'roster') x WHERE 'm'||(x->>'member_slot')=ev->>'by';
    result:=result||jsonb_build_array(jsonb_build_object('id',ev->>'id','activity_id',a->>'id','kind',coalesce(ev->>'kind','Progress update'),'actor_name',coalesce(name,'Former member'),'created_at',ev->>'at','body',ev->>'text','unread',acked,'receipts',rs));
   END LOOP;
  END LOOP;
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY x->>'created_at' DESC,x->>'id') FROM (SELECT x FROM jsonb_array_elements(result) x ORDER BY x->>'created_at' DESC,x->>'id' OFFSET p_offset LIMIT 100) z),'[]');
 END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 SELECT payload,revision INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 IF p_action='update' THEN
  IF p_request IS NULL OR p_kind IS NULL OR p_kind NOT IN ('Progress update','Issue','Clarification','Reply') OR p_body IS NULL OR length(btrim(p_body)) NOT BETWEEN 1 AND 2000 THEN RAISE EXCEPTION 'Invalid activity update'; END IF;
  SELECT x,(ord-1)::int INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(x,ord) WHERE x->>'id'=p_activity;
  IF NOT FOUND OR mid NOT IN (coalesce(a->>'createdBy',''),coalesce(a->>'ownerId',''),coalesce(a->>'coLeadId','')) OR a->>'status'='Cancelled' OR a->>'stage'='Cancelled' THEN RAISE EXCEPTION 'Activity update denied' USING ERRCODE='42501';END IF;
  events:=coalesce(a->'activityUpdates','[]');
  SELECT x INTO ev FROM jsonb_array_elements(events) x WHERE x->>'id'=p_request::text;
  IF FOUND THEN
   IF ev->>'by' IS DISTINCT FROM mid OR ev->>'kind' IS DISTINCT FROM p_kind OR ev->>'text' IS DISTINCT FROM btrim(p_body) THEN RAISE EXCEPTION 'Request ID already used' USING ERRCODE='42501';END IF;
   RETURN to_jsonb(p_request);
  END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'activities') x CROSS JOIN LATERAL jsonb_array_elements(coalesce(x->'activityUpdates','[]')) y WHERE y->>'id'=p_request::text) THEN RAISE EXCEPTION 'Request ID already used' USING ERRCODE='42501';END IF;
  recipients:=CASE WHEN a->>'createdBy'=mid THEN ARRAY[a->>'ownerId',a->>'coLeadId'] ELSE ARRAY[a->>'createdBy'] END;
  SELECT coalesce(jsonb_agg(jsonb_build_object('member_id','m'||m.member_slot,'acknowledged_at',null) ORDER BY m.member_slot),'[]') INTO rs FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)
  WHERE m.subsidiary_id=p_subsidiary AND m.active AND i.auth_user_id IS NOT NULL AND 'm'||m.member_slot=ANY(recipients) AND 'm'||m.member_slot<>mid;
  ev:=jsonb_build_object('id',p_request,'by',mid,'to',rs->0->>'member_id','at',clock_timestamp(),'kind',p_kind,'text',btrim(p_body),'acknowledged',false,'receipts',rs);
  events:=events||jsonb_build_array(ev);
 ELSIF p_action='ack' THEN
  SELECT x,(ord-1)::int INTO a,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY z(x,ord) WHERE EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(x->'activityUpdates','[]')) y WHERE y->>'id'=p_event::text);
  IF NOT FOUND OR mid NOT IN (coalesce(a->>'createdBy',''),coalesce(a->>'ownerId',''),coalesce(a->>'coLeadId','')) THEN RAISE EXCEPTION 'Activity acknowledgement denied' USING ERRCODE='42501';END IF;
  events:=a->'activityUpdates'; SELECT x,(ord-1)::int INTO ev,found_at FROM jsonb_array_elements(events) WITH ORDINALITY z(x,ord) WHERE x->>'id'=p_event::text;
  rs:=coalesce(ev->'receipts',CASE WHEN coalesce(ev->>'to','')<>'' THEN jsonb_build_array(jsonb_build_object('member_id',ev->>'to','acknowledged_at',CASE WHEN ev->>'acknowledged'='true' THEN ev->>'ackAt' END)) ELSE '[]'::jsonb END);
  IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(rs) x WHERE x->>'member_id'=mid) THEN RAISE EXCEPTION 'Only recipient may acknowledge' USING ERRCODE='42501';END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(rs) x WHERE x->>'member_id'=mid AND x->>'acknowledged_at' IS NOT NULL) THEN RETURN 'true';END IF;
  SELECT jsonb_agg(CASE WHEN x->>'member_id'=mid THEN x||jsonb_build_object('acknowledged_at',clock_timestamp()) ELSE x END ORDER BY ord) INTO rs FROM jsonb_array_elements(rs) WITH ORDINALITY z(x,ord);
  ev:=ev||jsonb_build_object('receipts',rs);
  IF ev->>'to'=mid THEN ev:=ev||jsonb_build_object('acknowledged',true,'ackAt',clock_timestamp()); END IF;
  events:=jsonb_set(events,ARRAY[found_at::text],ev,false);
 ELSE RAISE EXCEPTION 'Unknown activity operation';END IF;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=jsonb_set(w.payload,ARRAY['activities',pos::text,'activityUpdates'],events,true),revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'shared_activity_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',a->>'id','event_id',ev->>'id'));
 RETURN CASE WHEN p_action='update' THEN to_jsonb(p_request) ELSE 'true'::jsonb END;
END $$;
CREATE OR REPLACE FUNCTION public.orbit_shared_ui_activity_v2(p_subsidiary uuid,p_action text,p_activity text DEFAULT NULL,p_request uuid DEFAULT NULL,p_kind text DEFAULT NULL,p_body text DEFAULT NULL,p_offset integer DEFAULT 0,p_event uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO '' AS $$
 SELECT orbit_tenant_internal.shared_ui_activity(p_subsidiary,p_action,p_activity,p_request,p_kind,p_body,p_offset,p_event)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_activity(uuid,text,text,uuid,text,text,integer,uuid),public.orbit_shared_ui_activity_v2(uuid,text,text,uuid,text,text,integer,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_activity(uuid,text,text,uuid,text,text,integer,uuid),public.orbit_shared_ui_activity_v2(uuid,text,text,uuid,text,text,integer,uuid) TO authenticated;

-- Revision-only polling prevents transferring full tenant payloads when idle.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_revision(p_subsidiary uuid)
RETURNS bigint LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE a record; rev bigint;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 IF a.status='legacy' THEN SELECT revision INTO rev FROM public.orbit_workspace WHERE id='main';
 ELSE SELECT revision INTO rev FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL;END IF;
 IF rev IS NULL THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 RETURN rev;
END $$;
CREATE OR REPLACE FUNCTION public.orbit_shared_ui_revision_v2(p_subsidiary uuid)
RETURNS bigint LANGUAGE sql STABLE SECURITY INVOKER SET search_path TO '' AS $$
 SELECT orbit_tenant_internal.shared_ui_revision(p_subsidiary)
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.shared_ui_revision(uuid),public.orbit_shared_ui_revision_v2(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.shared_ui_revision(uuid),public.orbit_shared_ui_revision_v2(uuid) TO authenticated;
