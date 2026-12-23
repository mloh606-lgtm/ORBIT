-- Phase 2D draft setup metadata only; never opens a workspace or modifies NexPipo.
CREATE TABLE orbit_tenant_internal.setup_drafts(
 subsidiary_id uuid PRIMARY KEY REFERENCES orbit_tenant_internal.subsidiaries(id),
 revision bigint NOT NULL DEFAULT 0, step smallint NOT NULL DEFAULT 1 CHECK(step BETWEEN 1 AND 8),
 answers jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(answers)='object'), updated_at timestamptz NOT NULL DEFAULT now());
ALTER TABLE orbit_tenant_internal.setup_drafts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.setup_drafts FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.setup_kit(p_action text,p_subsidiary uuid,p_revision bigint DEFAULT NULL,p_step integer DEFAULT NULL,p_note text DEFAULT NULL,p_member_email text DEFAULT NULL,p_slot integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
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
 IF p_slot IS NULL OR p_slot NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Invalid member slot' USING ERRCODE='22023';END IF;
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
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.setup_kit(text,uuid,bigint,integer,text,text,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.setup_kit(text,uuid,bigint,integer,text,text,integer) TO authenticated;
CREATE FUNCTION public.orbit_subsidiary_setup_v1(p_action text,p_subsidiary uuid,p_revision bigint DEFAULT NULL,p_step integer DEFAULT NULL,p_note text DEFAULT NULL,p_member_email text DEFAULT NULL,p_slot integer DEFAULT NULL) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.setup_kit(p_action,p_subsidiary,p_revision,p_step,p_note,p_member_email,p_slot)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_setup_v1(text,uuid,bigint,integer,text,text,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_setup_v1(text,uuid,bigint,integer,text,text,integer) TO authenticated;
