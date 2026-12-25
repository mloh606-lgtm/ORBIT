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
