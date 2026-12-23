-- Phase 2B pilot. No activation, legacy write change, or membership assignment.
-- A stable, subsidiary-local member slot is required before operational writes.
ALTER TABLE orbit_tenant_internal.memberships ADD COLUMN member_slot smallint CHECK(member_slot BETWEEN 1 AND 5);
CREATE UNIQUE INDEX orbit_membership_slot_unique ON orbit_tenant_internal.memberships(subsidiary_id,member_slot) WHERE member_slot IS NOT NULL;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.directory() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(jsonb_agg(to_jsonb(a) || jsonb_build_object('member_slot',m.member_slot) ORDER BY a.name),'[]'::jsonb)
 FROM orbit_tenant_internal.authorized_workspaces() a
 LEFT JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=a.subsidiary_id AND m.email=lower(auth.jwt()->>'email') AND a.status='active' AND m.active
$$;
-- Narrow commands only. No arbitrary payload, assignment, completion, plan rank,
-- timeline, deletion, or legacy write is permitted through this pilot endpoint.
CREATE FUNCTION orbit_tenant_internal.write_activity(p_subsidiary uuid,p_expected_revision bigint,p_action text,p_activity text,p_title text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE actor record; w record; member_id text; item jsonb; pos bigint; new_payload jsonb; new_id text; title text:=btrim(p_title); next_revision bigint;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 -- Lock authorization rows for the duration of the write; revocation cannot race the commit.
 SELECT m.persona,m.member_slot,i.email INTO actor
 FROM orbit_tenant_internal.subsidiaries s
 JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id
 JOIN orbit_tenant_internal.identities i ON i.email=m.email
 WHERE s.id=p_subsidiary AND s.status='active' AND m.active AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email')
 FOR SHARE OF s,m,i;
 IF NOT FOUND OR actor.persona NOT IN ('admin','lead','pm','member') OR actor.member_slot IS NULL THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 SELECT revision,payload INTO w FROM orbit_tenant_internal.workspace_snapshots
 WHERE subsidiary_id=p_subsidiary AND activated_at IS NOT NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_WRITE_DENIED' USING ERRCODE='42501';END IF;
 member_id:='m'||actor.member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=member_id) THEN RAISE EXCEPTION 'ORBIT_MEMBER_SLOT_UNAVAILABLE' USING ERRCODE='42501';END IF;
 IF p_expected_revision IS DISTINCT FROM w.revision THEN RAISE EXCEPTION 'ORBIT_REVISION_CONFLICT' USING ERRCODE='40001';END IF;
 IF title IS NULL OR length(title) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'Title must contain 1–250 characters' USING ERRCODE='22023';END IF;
 IF p_action='create' AND p_activity IS NULL THEN
  new_id:=gen_random_uuid()::text;
  item:=jsonb_build_object('id',new_id,'title',title,'createdBy',member_id,'ownerId',member_id,'coLeadId','','type','To-do','status','Planned','stage','To do','progress',0,'priority','Normal','notes','','customerId','','date',(now() AT TIME ZONE 'Asia/Kuala_Lumpur')::date,'createdAt',now(),'planOrder','{}'::jsonb);
  new_payload:=jsonb_set(w.payload,'{activities}',(w.payload->'activities')||jsonb_build_array(item));
 ELSIF p_action='rename' AND p_activity IS NOT NULL THEN
  SELECT x.item,x.ord INTO item,pos FROM jsonb_array_elements(w.payload->'activities') WITH ORDINALITY x(item,ord) WHERE x.item->>'id'=p_activity;
  IF NOT FOUND OR (SELECT count(*) FROM jsonb_array_elements(w.payload->'activities') x WHERE x->>'id'=p_activity)<>1 THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_NOT_FOUND' USING ERRCODE='42501';END IF;
  IF actor.persona='member' AND item->>'createdBy' IS DISTINCT FROM member_id THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_WRITE_DENIED' USING ERRCODE='42501';END IF;
  new_id:=p_activity;
  new_payload:=jsonb_set(w.payload,ARRAY['activities',(pos-1)::text,'title'],to_jsonb(title),false);
 ELSE RAISE EXCEPTION 'Unsupported activity command' USING ERRCODE='22023';END IF;
 UPDATE orbit_tenant_internal.workspace_snapshots SET payload=new_payload,revision=w.revision+1,updated_at=now() WHERE subsidiary_id=p_subsidiary RETURNING revision INTO next_revision;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor.email,'activity_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',new_id,'revision',next_revision));
 RETURN jsonb_build_object('subsidiary_id',p_subsidiary,'activity_id',new_id,'revision',next_revision);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.write_activity(uuid,bigint,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.write_activity(uuid,bigint,text,text,text) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_activity_write_v1(p_subsidiary uuid,p_expected_revision bigint,p_action text,p_activity text,p_title text) RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.write_activity(p_subsidiary,p_expected_revision,p_action,p_activity,p_title)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_activity_write_v1(uuid,bigint,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_activity_write_v1(uuid,bigint,text,text,text) TO authenticated;
