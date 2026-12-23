-- Supersedes orbit_pigeonhole_foundation.sql; requires unified cutover.
BEGIN;
ALTER TABLE orbit_tenant_internal.intray_requests
 ADD COLUMN IF NOT EXISTS attention_recipient uuid REFERENCES auth.users(id),
 ADD COLUMN IF NOT EXISTS attention_reason text,
 ADD COLUMN IF NOT EXISTS attention_acknowledged_at timestamptz,
 ADD COLUMN IF NOT EXISTS attention_resolved_at timestamptz,
 ADD COLUMN IF NOT EXISTS attention_response text,
 ADD COLUMN IF NOT EXISTS attention_sender_name text,
 ADD COLUMN IF NOT EXISTS attention_recipient_name text;
ALTER TABLE orbit_tenant_internal.intray_requests ADD CONSTRAINT scoped_intray_attention_fields CHECK (
 (attention_activity_id IS NULL AND attention_recipient IS NULL AND attention_reason IS NULL AND attention_acknowledged_at IS NULL AND attention_resolved_at IS NULL AND attention_response IS NULL AND attention_sender_name IS NULL AND attention_recipient_name IS NULL)
 OR (attention_activity_id IS NOT NULL AND length(btrim(attention_activity_id))>0 AND attention_recipient IS NOT NULL AND attention_reason IS NOT NULL AND attention_reason IN ('decision','approval','assistance','risk','information') AND attention_sender_name IS NOT NULL AND attention_recipient_name IS NOT NULL AND status='In-tray' AND activity_id IS NULL AND (attention_resolved_at IS NULL OR (attention_acknowledged_at IS NOT NULL AND attention_response IS NOT NULL AND length(btrim(attention_response)) BETWEEN 1 AND 4000)))
);
CREATE UNIQUE INDEX scoped_attention_one_open ON orbit_tenant_internal.intray_requests(subsidiary_id,attention_activity_id,attention_recipient,created_by) WHERE attention_activity_id IS NOT NULL AND attention_resolved_at IS NULL;
CREATE INDEX scoped_attention_recipient ON orbit_tenant_internal.intray_requests(subsidiary_id,attention_recipient,created_at DESC) WHERE attention_activity_id IS NOT NULL;
CREATE OR REPLACE FUNCTION public.orbit_attention_v1(p_subsidiary uuid DEFAULT NULL,p_action text DEFAULT 'list',p_id uuid DEFAULT NULL,p_fields jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '5s' AS $$
DECLARE me uuid:=auth.uid(); scope record; actor record; target record; w jsonb; act jsonb; t orbit_tenant_internal.intray_requests%rowtype; aid text; msg text; reason text; recipient uuid; result jsonb; recipients jsonb;
BEGIN
 IF me IS NULL OR lower(auth.jwt()->>'email') IS NULL OR NOT EXISTS(SELECT 1 FROM auth.users u WHERE u.id=me AND lower(u.email)=lower(auth.jwt()->>'email')) THEN RAISE EXCEPTION 'Working account required' USING ERRCODE='42501'; END IF;
 IF p_action='overview' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.created_at DESC,q.id),'[]') INTO result FROM (
   SELECT r.id,r.subsidiary_id,a.name AS subsidiary_name,r.title,r.description,r.attention_activity_id,r.attention_reason,r.attention_sender_name,r.attention_recipient_name,r.attention_acknowledged_at,r.attention_resolved_at,r.attention_response,r.created_at,r.version
   FROM orbit_tenant_internal.intray_requests r JOIN orbit_tenant_internal.authorized_workspaces() a ON a.subsidiary_id=r.subsidiary_id
   WHERE a.persona='admin' AND a.executive_role IN ('ceo','coo') AND r.attention_activity_id IS NOT NULL AND r.attention_recipient=me AND r.attention_resolved_at IS NULL ORDER BY r.created_at DESC,r.id
  ) q;
  RETURN jsonb_build_object('records',result);
 END IF;
 SELECT * INTO scope FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.subsidiary_id=p_subsidiary;
 IF NOT FOUND OR scope.persona='observer' THEN RAISE EXCEPTION 'Workspace access denied' USING ERRCODE='42501'; END IF;
 IF scope.status='legacy' THEN
  SELECT e.member_slot,e.role AS persona,e.executive_role,coalesce(nullif(e.display_name,''),e.email) AS name INTO actor FROM public.orbit_allowed_emails e WHERE e.email=lower(auth.jwt()->>'email') AND e.is_active AND e.role<>'observer' AND e.member_slot IS NOT NULL FOR SHARE OF e;
 ELSE
  SELECT m.member_slot,m.persona,m.executive_role,coalesce(nullif(i.display_name,''),i.email) AS name INTO actor FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL AND i.auth_user_id=me AND i.email=lower(auth.jwt()->>'email') FOR SHARE OF m,i;
 END IF;
 IF NOT FOUND THEN RAISE EXCEPTION 'Working account required' USING ERRCODE='42501'; END IF;
 IF p_action='list' THEN
  IF scope.status='legacy' THEN
   SELECT coalesce(jsonb_agg(jsonb_build_object('id',u.id,'name',coalesce(nullif(e.display_name,''),e.email),'level',CASE WHEN e.executive_role='ceo' THEN 'L1' ELSE 'L2' END) ORDER BY e.executive_role,e.display_name),'[]') INTO recipients FROM public.orbit_allowed_emails e JOIN auth.users u ON lower(u.email)=e.email WHERE e.is_active AND e.role='admin' AND e.executive_role IN ('ceo','coo') AND u.id<>me AND e.member_slot IS NOT NULL;
  ELSE
   SELECT coalesce(jsonb_agg(jsonb_build_object('id',i.auth_user_id,'name',coalesce(nullif(i.display_name,''),i.email),'level',CASE WHEN m.executive_role='ceo' THEN 'L1' ELSE 'L2' END) ORDER BY m.executive_role,i.display_name),'[]') INTO recipients FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo') AND i.auth_user_id IS NOT NULL AND i.auth_user_id<>me AND m.member_slot IS NOT NULL;
  END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.created_at DESC,q.id),'[]') INTO result FROM (
   SELECT r.id,r.subsidiary_id,r.title,r.description,r.attention_activity_id,r.attention_reason,r.attention_sender_name,r.attention_recipient_name,r.attention_acknowledged_at,r.attention_resolved_at,r.attention_response,r.created_at,r.version,(r.created_by=me) AS sent,(r.attention_recipient=me AND actor.persona='admin' AND actor.executive_role IN ('ceo','coo')) AS received
   FROM orbit_tenant_internal.intray_requests r WHERE r.subsidiary_id=p_subsidiary AND r.attention_activity_id IS NOT NULL AND (r.created_by=me OR (r.attention_recipient=me AND actor.persona='admin' AND actor.executive_role IN ('ceo','coo'))) ORDER BY r.created_at DESC,r.id
  ) q;
  RETURN jsonb_build_object('recipients',recipients,'records',result);
 END IF;
 IF p_id IS NULL OR jsonb_typeof(p_fields) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid attention request'; END IF;
 IF p_action='submit' THEN
  aid:=nullif(btrim(p_fields->>'activity_id'),'');msg:=btrim(p_fields->>'message');reason:=p_fields->>'reason';recipient:=(p_fields->>'recipient')::uuid;
  IF aid IS NULL OR msg IS NULL OR length(msg) NOT BETWEEN 1 AND 4000 OR reason IS NULL OR reason NOT IN ('decision','approval','assistance','risk','information') OR recipient IS NULL OR recipient=me THEN RAISE EXCEPTION 'Choose an authority, reason and message'; END IF;
  IF scope.status='legacy' THEN
   SELECT coalesce(nullif(e.display_name,''),e.email) AS name INTO target FROM public.orbit_allowed_emails e JOIN auth.users u ON lower(u.email)=e.email WHERE u.id=recipient AND e.is_active AND e.role='admin' AND e.executive_role IN ('ceo','coo') AND e.member_slot IS NOT NULL FOR SHARE OF e;
  ELSE
   SELECT coalesce(nullif(i.display_name,''),i.email) AS name INTO target FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo') AND i.auth_user_id=recipient AND m.member_slot IS NOT NULL FOR SHARE OF m,i;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Recipient is not assigned authority in this subsidiary' USING ERRCODE='42501'; END IF;
  IF scope.status='legacy' THEN SELECT payload INTO w FROM public.orbit_workspace WHERE id='main' FOR SHARE;
  ELSE SELECT payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR SHARE; END IF;
  SELECT a INTO STRICT act FROM jsonb_array_elements(w->'activities') a WHERE a->>'id'=aid;
  IF actor.persona<>'admin' AND NOT coalesce('m'||actor.member_slot::text IN (act->>'ownerId',act->>'coLeadId',act->>'createdBy'),false) THEN RAISE EXCEPTION 'Only assigned staff or the creator may raise this activity' USING ERRCODE='42501'; END IF;
  IF lower(coalesce(act->>'status','')) IN ('done','completed','closed','cancelled','canceled','archived') OR lower(coalesce(act->>'stage','')) IN ('done','completed','closed','cancelled','canceled','archived') THEN RAISE EXCEPTION 'Activity is closed'; END IF;
  INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,created_by,attention_activity_id,attention_recipient,attention_reason,attention_sender_name,attention_recipient_name)
  VALUES(p_subsidiary,p_id,left(coalesce(nullif(btrim(act->>'title'),''),'Untitled activity'),200),msg,me,aid,recipient,reason,actor.name,target.name)
  ON CONFLICT DO NOTHING;
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id;
  IF NOT FOUND THEN
   SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND attention_activity_id=aid AND attention_recipient=recipient AND created_by=me AND attention_resolved_at IS NULL;
  END IF;
  IF NOT FOUND OR t.created_by IS DISTINCT FROM me OR t.attention_activity_id IS DISTINCT FROM aid OR t.attention_recipient IS DISTINCT FROM recipient OR t.attention_reason IS DISTINCT FROM reason OR t.description IS DISTINCT FROM msg THEN RAISE EXCEPTION 'An open attention request already exists; check its status before sending another'; END IF;
 ELSIF p_action IN ('acknowledge','resolve') THEN
  IF actor.persona<>'admin' OR actor.executive_role NOT IN ('ceo','coo') OR actor.executive_role IS NULL THEN RAISE EXCEPTION 'Assigned authority required' USING ERRCODE='42501'; END IF;
  SELECT * INTO t FROM orbit_tenant_internal.intray_requests WHERE subsidiary_id=p_subsidiary AND id=p_id AND attention_activity_id IS NOT NULL AND attention_recipient=me FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attention request unavailable' USING ERRCODE='42501'; END IF;
  IF t.attention_resolved_at IS NOT NULL THEN RETURN jsonb_build_object('id',t.id,'version',t.version,'resolved',true); END IF;
  IF p_action='acknowledge' AND t.attention_acknowledged_at IS NOT NULL THEN RETURN jsonb_build_object('id',t.id,'version',t.version); END IF;
  IF (p_fields->>'version')::bigint IS DISTINCT FROM t.version THEN RAISE EXCEPTION 'Attention request changed; refresh' USING ERRCODE='40001'; END IF;
  IF p_action='resolve' THEN
   msg:=btrim(p_fields->>'response');
   IF msg IS NULL OR length(msg) NOT BETWEEN 1 AND 4000 THEN RAISE EXCEPTION 'Enter a response'; END IF;
   UPDATE orbit_tenant_internal.intray_requests SET attention_acknowledged_at=coalesce(attention_acknowledged_at,now()),attention_resolved_at=now(),attention_response=msg,version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  ELSE
   UPDATE orbit_tenant_internal.intray_requests SET attention_acknowledged_at=now(),version=version+1,updated_at=now() WHERE subsidiary_id=p_subsidiary AND id=p_id RETURNING * INTO t;
  END IF;
 ELSE RAISE EXCEPTION 'Unknown attention action';
 END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(lower(auth.jwt()->>'email'),'attention_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',t.id,'activity_id',t.attention_activity_id,'version',t.version));
 RETURN jsonb_build_object('id',t.id,'version',t.version,'resolved',t.attention_resolved_at IS NOT NULL);
END $$;
REVOKE ALL ON FUNCTION public.orbit_attention_v1(uuid,text,uuid,jsonb) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.orbit_attention_v1(uuid,text,uuid,jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
CREATE OR REPLACE FUNCTION public.foreward_bootstrap_v1()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  result jsonb; group_data jsonb; legacy_role text;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RETURN jsonb_build_object('authorized',false);END IF;
  -- Existing subsidiary membership and executive designation are the sole gate.
  group_data:=public.foreward_group_overview_v1();
  IF jsonb_array_length(coalesce(group_data->'subsidiaries','[]'))=0 THEN RETURN jsonb_build_object('authorized',false);END IF;
  SELECT x->>'executive_role' INTO legacy_role FROM jsonb_array_elements(group_data->'subsidiaries') x WHERE x->>'status'='legacy';
  IF legacy_role IS NULL THEN
    RETURN jsonb_build_object('authorized',true,'legacy_authorized',false,'group',group_data,'attention',public.orbit_attention_v1(NULL,'overview'));
  END IF;
  SELECT jsonb_build_object(
    'authorized', true,
    'legacy_authorized',true,
    'executive_role',legacy_role,
    'group',group_data,
    'workspace', (SELECT payload FROM public.orbit_workspace WHERE id = 'main'),
    'tray', COALESCE((
      SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at DESC, t.id DESC)
      FROM (SELECT id,title,description,status,category,start_date,due_date,created_at,assigned_slot FROM public.orbit_intray) t
    ), '[]'::jsonb),
    'commitments', COALESCE((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.request_id) FROM public.orbit_direction_commitments c), '[]'::jsonb),
    'outcomes', COALESCE((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.request_id) FROM public.orbit_direction_outcomes o), '[]'::jsonb),
    'organisation', (SELECT to_jsonb(p) FROM (
      SELECT organisation_name,workspace_name,business_type,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config
      FROM public.orbit_organisation WHERE id = true
    ) p)
  ) INTO result;
  RETURN result || jsonb_build_object('attention',public.orbit_attention_v1(NULL,'overview'));
END;
$function$
;
COMMIT;
