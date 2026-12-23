-- Super Admin appointment management; live legacy source remains authoritative.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.registry(p_action text,p_details jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='3s'
AS $$
DECLARE actor text:=lower(auth.jwt()->>'email'); is_super boolean; s uuid; target text; display text; persona text; exec_role text; active boolean; total int;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=actor AND a.is_active AND a.role='admin') THEN
 RAISE EXCEPTION 'Administrator access required' USING ERRCODE='42501'; END IF;
 SELECT count(*) INTO total FROM orbit_tenant_internal.super_admins sa JOIN public.orbit_allowed_emails a ON a.email=sa.email AND a.is_active AND a.role='admin';
 is_super:=total=2 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins WHERE email=actor) AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=auth.uid() AND lower(u.email)=actor AND u.email_confirmed_at IS NOT NULL);
 IF p_action='list' THEN
 IF NOT is_super THEN RETURN jsonb_build_object('ready',false,'super_admin_count',total,'can_manage',false); END IF;
 RETURN jsonb_build_object('ready',true,'can_manage',true,'super_admin_count',total,
 'subsidiaries',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.status DESC,x.name),'[]'::jsonb) FROM orbit_tenant_internal.subsidiaries x),
 'memberships',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.display_name),'[]'::jsonb) FROM (
 SELECT m.subsidiary_id,m.email,i.display_name,m.persona,m.executive_role,m.active FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries ss ON ss.id=m.subsidiary_id AND ss.status<>'legacy'
 UNION ALL SELECT ss.id,a.email,coalesce(nullif(btrim(a.display_name),''),a.email),a.role,nullif(a.executive_role,'none'),a.is_active FROM public.orbit_allowed_emails a CROSS JOIN orbit_tenant_internal.subsidiaries ss WHERE ss.status='legacy'
 ) x));
 END IF;
 IF NOT is_super THEN RAISE EXCEPTION 'Two confirmed Super Admins required' USING ERRCODE='42501'; END IF;
 IF p_action='create' THEN
 INSERT INTO orbit_tenant_internal.subsidiaries(name) VALUES(btrim(p_details->>'name')) RETURNING id INTO s;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'create_draft',jsonb_build_object('subsidiary_id',s));
 RETURN jsonb_build_object('id',s);
 ELSIF p_action='membership' THEN
 s:=(p_details->>'subsidiary_id')::uuid; target:=lower(btrim(p_details->>'email')); display:=btrim(p_details->>'display_name'); persona:=p_details->>'persona'; exec_role:=nullif(p_details->>'executive_role',''); active:=(p_details->>'active')::boolean;
 IF exec_role IS NOT NULL AND persona IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'CEO and COO designations require Administrator persona' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=s AND status='draft' FOR UPDATE) THEN RAISE EXCEPTION 'Only draft subsidiary memberships can be changed here' USING ERRCODE='42501'; END IF;
 INSERT INTO orbit_tenant_internal.identities(email,display_name) VALUES(target,display) ON CONFLICT(email) DO NOTHING;
 INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,executive_role,active) VALUES(s,target,persona,exec_role,active)
 ON CONFLICT(subsidiary_id,email) DO UPDATE SET persona=EXCLUDED.persona,executive_role=EXCLUDED.executive_role,active=EXCLUDED.active;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'draft_membership',jsonb_build_object('subsidiary_id',s,'email',target,'persona',persona,'executive_role',exec_role,'active',active));
 RETURN jsonb_build_object('saved',true);
 END IF;
 RAISE EXCEPTION 'Unknown registry action' USING ERRCODE='22023';
END;
$$;
-- Enforce the same executive eligibility in every subsidiary.
ALTER TABLE orbit_tenant_internal.memberships ADD CONSTRAINT orbit_executive_requires_admin CHECK(executive_role IS NULL OR persona='admin');
CREATE FUNCTION orbit_tenant_internal.executive_kit(p_action text,p_subsidiary uuid,p_email text,p_expected_role text,p_role text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE gate jsonb; actor text:=lower(auth.jwt()->>'email'); target_sub record; target_member record; target text:=lower(btrim(p_email)); old_role text; can_legacy boolean; result jsonb;
BEGIN
 gate:=orbit_tenant_internal.registry('list','{}');
 IF gate->>'can_manage' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin access required' USING ERRCODE='42501';END IF;
 -- Preserve the original legacy CEO designation authority and protect the legacy CEO.
 can_legacy:=EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=actor AND a.is_active AND a.role='admin' AND a.executive_role='ceo');
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.subsidiary_name,x.display_name),'[]') INTO result FROM (
   SELECT s.id AS subsidiary_id,s.name AS subsidiary_name,s.status AS workspace_status,m.email,i.display_name,m.persona,coalesce(m.executive_role,'none') AS executive_role,m.active,m.member_slot,
    (i.auth_user_id IS NOT NULL AND m.member_slot IS NOT NULL AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL)) AS verified,
    (s.status='active' AND w.activated_at IS NOT NULL AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo') AND i.auth_user_id IS NOT NULL AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL)) AS foreward_access,
    (s.status='active' AND w.activated_at IS NOT NULL AND m.active AND m.persona='admin' AND m.member_slot IS NOT NULL AND i.auth_user_id IS NOT NULL AND EXISTS(SELECT 1 FROM auth.users u WHERE u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL)) AS editable
   FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id AND s.status<>'legacy' LEFT JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=s.id
   UNION ALL
   SELECT s.id,s.name,s.status,a.email,coalesce(nullif(btrim(a.display_name),''),a.email),a.role,coalesce(a.executive_role,'none'),a.is_active,a.member_slot,
    EXISTS(SELECT 1 FROM auth.users u WHERE lower(u.email)=a.email AND u.email_confirmed_at IS NOT NULL),
    (a.is_active AND a.role='admin' AND a.executive_role IN ('ceo','coo')),
    (can_legacy AND a.is_active AND a.role='admin' AND a.executive_role<>'ceo')
   FROM public.orbit_allowed_emails a CROSS JOIN orbit_tenant_internal.subsidiaries s WHERE s.status='legacy'
  ) x;
  RETURN jsonb_build_object('rows',result);
 ELSIF p_action='set' THEN
  IF p_expected_role IS NULL OR p_expected_role NOT IN ('none','ceo','coo') OR p_role IS NULL OR p_role NOT IN ('none','ceo','coo') OR target IS NULL THEN RAISE EXCEPTION 'Invalid executive appointment' USING ERRCODE='22023';END IF;
  SELECT id,name,status INTO target_sub FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
  IF NOT FOUND OR target_sub.status='draft' THEN RAISE EXCEPTION 'Use draft membership setup; activation is not allowed' USING ERRCODE='42501';END IF;
  IF target_sub.status='legacy' THEN
   IF NOT can_legacy OR p_role='ceo' OR p_expected_role='ceo' THEN RAISE EXCEPTION 'Legacy CEO appointment is protected; only the current CEO can designate a COO' USING ERRCODE='42501';END IF;
   -- Preserve the existing legacy command's lock order, validation and authority.
   LOCK TABLE public.orbit_allowed_emails IN SHARE ROW EXCLUSIVE MODE;
   SELECT a.member_slot,coalesce(a.executive_role,'none') AS executive_role INTO target_member FROM public.orbit_allowed_emails a WHERE a.email=target AND a.is_active AND a.role='admin';
   IF NOT FOUND THEN RAISE EXCEPTION 'Eligible administrator required' USING ERRCODE='42501';END IF;
   IF target_member.executive_role IS DISTINCT FROM p_expected_role THEN RAISE EXCEPTION 'ORBIT_APPOINTMENT_CONFLICT' USING ERRCODE='40001';END IF;
   PERFORM public.orbit_set_executive_role(target_member.member_slot::smallint,p_role);
  ELSE
   IF target_sub.status<>'active' OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=target_sub.id AND w.activated_at IS NOT NULL) THEN RAISE EXCEPTION 'Workspace inactive' USING ERRCODE='42501';END IF;
   SELECT coalesce(a.executive_role,'none') AS executive_role INTO target_member FROM orbit_tenant_internal.memberships a JOIN orbit_tenant_internal.identities i ON i.email=a.email JOIN auth.users u ON u.id=i.auth_user_id AND lower(u.email)=i.email AND u.email_confirmed_at IS NOT NULL WHERE a.subsidiary_id=target_sub.id AND a.email=target AND a.active AND a.persona='admin' AND a.member_slot IS NOT NULL FOR UPDATE OF a;
   IF NOT FOUND THEN RAISE EXCEPTION 'Verified active administrator required' USING ERRCODE='42501';END IF;
   IF target_member.executive_role IS DISTINCT FROM p_expected_role THEN RAISE EXCEPTION 'ORBIT_APPOINTMENT_CONFLICT' USING ERRCODE='40001';END IF;
   UPDATE orbit_tenant_internal.memberships SET executive_role=nullif(p_role,'none') WHERE subsidiary_id=target_sub.id AND email=target;
  END IF;
  INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'executive_appointment',jsonb_build_object('subsidiary_id',target_sub.id,'email',target,'previous_role',p_expected_role,'executive_role',p_role));
  RETURN jsonb_build_object('saved',true,'subsidiary_id',target_sub.id);
 END IF;
 RAISE EXCEPTION 'Unknown executive kit action' USING ERRCODE='22023';
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.executive_kit(text,uuid,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.executive_kit(text,uuid,text,text,text) TO authenticated;
CREATE FUNCTION public.orbit_executive_kit_v1(p_action text,p_subsidiary uuid DEFAULT NULL,p_email text DEFAULT NULL,p_expected_role text DEFAULT NULL,p_role text DEFAULT NULL) RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.executive_kit(p_action,p_subsidiary,p_email,p_expected_role,p_role)$$;
REVOKE ALL ON FUNCTION public.orbit_executive_kit_v1(text,uuid,text,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_executive_kit_v1(text,uuid,text,text,text) TO authenticated;
