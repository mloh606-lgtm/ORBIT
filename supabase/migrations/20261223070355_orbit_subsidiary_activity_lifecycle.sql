-- Phase 2C, isolated activity lifecycle. No change to legacy ORBIT or activation.
CREATE TABLE orbit_tenant_internal.activity_leases(
 subsidiary_id uuid REFERENCES orbit_tenant_internal.subsidiaries(id), activity_id text,
 holder_uid uuid NOT NULL, holder_slot smallint NOT NULL, tab_token uuid NOT NULL, expires_at timestamptz NOT NULL,
 PRIMARY KEY(subsidiary_id,activity_id));
ALTER TABLE orbit_tenant_internal.activity_leases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.activity_leases FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.activity_actor(sid uuid) RETURNS TABLE(persona text,member_slot smallint,email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
BEGIN
 RETURN QUERY SELECT m.persona,m.member_slot,i.email FROM orbit_tenant_internal.subsidiaries s
 JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id JOIN orbit_tenant_internal.identities i ON i.email=m.email
 WHERE s.id=sid AND s.status='active' AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL AND auth.uid() IS NOT NULL AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email') FOR SHARE OF s,m,i;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.activity_actor(uuid) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.activity_lease(p_subsidiary uuid,p_activity text,p_token uuid,p_action text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; a jsonb; l orbit_tenant_internal.activity_leases%ROWTYPE; mid text; acquired boolean:=false;
BEGIN
 IF p_activity IS NULL OR length(p_activity) NOT BETWEEN 1 AND 200 OR p_token IS NULL OR p_action IS NULL OR p_action NOT IN ('acquire','renew','release') THEN RAISE EXCEPTION 'Invalid lease request' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT actor FROM orbit_tenant_internal.activity_actor(p_subsidiary);
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 mid:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN RAISE EXCEPTION 'Unbound member slot' USING ERRCODE='42501';END IF;
 IF p_action='release' THEN
 DELETE FROM orbit_tenant_internal.activity_leases WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND holder_uid=auth.uid() AND tab_token=p_token;
 RETURN jsonb_build_object('released',FOUND);END IF;
 SELECT x INTO a FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity;
 IF a IS NULL OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
 IF actor.persona='member' AND mid IS DISTINCT FROM a->>'createdBy' AND mid IS DISTINCT FROM a->>'ownerId' AND mid IS DISTINCT FROM a->>'coLeadId' AND mid IS DISTINCT FROM a->>'assignedBy' THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 IF p_action='acquire' THEN
 INSERT INTO orbit_tenant_internal.activity_leases VALUES(p_subsidiary,p_activity,auth.uid(),actor.member_slot,p_token,clock_timestamp()+interval '90 seconds')
 ON CONFLICT(subsidiary_id,activity_id) DO UPDATE SET holder_uid=EXCLUDED.holder_uid,holder_slot=EXCLUDED.holder_slot,tab_token=EXCLUDED.tab_token,expires_at=EXCLUDED.expires_at
 WHERE activity_leases.expires_at<=clock_timestamp() OR (activity_leases.holder_uid=auth.uid() AND activity_leases.holder_slot=actor.member_slot AND activity_leases.tab_token=p_token)
 RETURNING * INTO l;
 ELSE
 UPDATE orbit_tenant_internal.activity_leases SET expires_at=clock_timestamp()+interval '90 seconds'
 WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND holder_uid=auth.uid() AND holder_slot=actor.member_slot AND tab_token=p_token AND expires_at>clock_timestamp() RETURNING * INTO l;
 END IF;
 acquired:=FOUND;
 IF NOT acquired THEN SELECT * INTO l FROM orbit_tenant_internal.activity_leases WHERE subsidiary_id=p_subsidiary AND activity_id=p_activity AND expires_at>clock_timestamp();END IF;
 RETURN jsonb_build_object('acquired',acquired,'locked',l.activity_id IS NOT NULL,'revision',w.revision,'activity',a,
 'editor',CASE WHEN l.activity_id IS NOT NULL THEN coalesce((SELECT i.display_name FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i ON i.email=m.email WHERE m.subsidiary_id=p_subsidiary AND m.member_slot=l.holder_slot AND m.active AND i.auth_user_id=l.holder_uid),'Another team member') END,'expires_at',l.expires_at);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.activity_lease(uuid,text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.activity_lease(uuid,text,uuid,text) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_activity_lease_v1(p_subsidiary uuid,p_activity text,p_token uuid,p_action text) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,p_token,p_action)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_activity_lease_v1(uuid,text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_activity_lease_v1(uuid,text,uuid,text) TO authenticated;
CREATE FUNCTION orbit_tenant_internal.lifecycle(p_subsidiary uuid,p_expected_revision bigint,p_activity text,p_token uuid,p_action text,p_patch jsonb DEFAULT '{}') RETURNS jsonb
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
 IF p_patch='{}' OR p_patch-ARRAY['title','notes','priority','date']<>'{}' THEN RAISE EXCEPTION 'Invalid edit fields' USING ERRCODE='22023';END IF;
 IF p_patch?'title' THEN IF jsonb_typeof(p_patch->'title')<>'string' OR length(btrim(p_patch->>'title')) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'Invalid title' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('title',btrim(p_patch->>'title'));END IF;
 IF p_patch?'notes' THEN IF jsonb_typeof(p_patch->'notes')<>'string' OR length(p_patch->>'notes')>4000 THEN RAISE EXCEPTION 'Invalid notes' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('notes',p_patch->>'notes');END IF;
 IF p_patch?'priority' THEN IF jsonb_typeof(p_patch->'priority')<>'string' OR p_patch->>'priority' NOT IN ('Low','Normal','High','Critical') THEN RAISE EXCEPTION 'Invalid priority' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('priority',p_patch->>'priority');END IF;
 IF p_patch?'date' THEN IF jsonb_typeof(p_patch->'date')<>'string' OR p_patch->>'date'!~'^\\d{4}-\\d{2}-\\d{2}$' THEN RAISE EXCEPTION 'Invalid date' USING ERRCODE='22023';END IF;a:=a||jsonb_build_object('date',(p_patch->>'date')::date);END IF;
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
REVOKE ALL ON FUNCTION orbit_tenant_internal.lifecycle(uuid,bigint,text,uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.lifecycle(uuid,bigint,text,uuid,text,jsonb) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_activity_lifecycle_v1(p_subsidiary uuid,p_expected_revision bigint,p_activity text,p_token uuid,p_action text,p_patch jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.lifecycle(p_subsidiary,p_expected_revision,p_activity,p_token,p_action,p_patch)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_activity_lifecycle_v1(uuid,bigint,text,uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_activity_lifecycle_v1(uuid,bigint,text,uuid,text,jsonb) TO authenticated;
ALTER FUNCTION orbit_tenant_internal.write_activity(uuid,bigint,text,text,text) RENAME TO write_activity_base;
REVOKE ALL ON FUNCTION orbit_tenant_internal.write_activity_base(uuid,bigint,text,text,text) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.write_activity(p_subsidiary uuid,p_expected_revision bigint,p_action text,p_activity text,p_title text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE token uuid:=gen_random_uuid(); l jsonb;
BEGIN
 IF p_action='create' AND p_activity IS NULL THEN RETURN orbit_tenant_internal.write_activity_base(p_subsidiary,p_expected_revision,p_action,p_activity,p_title);END IF;
 IF p_action IS DISTINCT FROM 'rename' OR p_activity IS NULL THEN RAISE EXCEPTION 'Unsupported activity command' USING ERRCODE='22023';END IF;
 l:=orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,token,'acquire');
 IF l->>'acquired' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: %',coalesce(l->>'editor','Another team member') USING ERRCODE='42501';END IF;
 RETURN orbit_tenant_internal.lifecycle(p_subsidiary,p_expected_revision,p_activity,token,'edit',jsonb_build_object('title',p_title));
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.write_activity(uuid,bigint,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.write_activity(uuid,bigint,text,text,text) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_subsidiary_activity_write_v1(p_subsidiary uuid,p_expected_revision bigint,p_action text,p_activity text,p_title text) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.write_activity(p_subsidiary,p_expected_revision,p_action,p_activity,p_title)$$;
