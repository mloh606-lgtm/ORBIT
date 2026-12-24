BEGIN;
CREATE FUNCTION orbit_tenant_internal.manage_membership(p_subsidiary uuid,p_email text,p_expected_active boolean,p_action text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE target text:=lower(btrim(p_email)); actor text:=lower(auth.jwt()->>'email'); s text; old_active boolean; old_role text; old_persona text; next_active boolean;
BEGIN
IF auth.uid() IS NULL OR (orbit_tenant_internal.registry('list','{}')->>'can_manage') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin required' USING ERRCODE='42501'; END IF;
IF p_action IS NULL OR p_action NOT IN ('suspend','reinstate','remove') OR p_expected_active IS NULL THEN RAISE EXCEPTION 'Invalid membership action'; END IF;
SELECT status INTO s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
IF s IS NULL OR s NOT IN ('legacy','active') THEN RAISE EXCEPTION 'Live subsidiary required'; END IF;
IF target=actor OR EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins WHERE email=target) THEN RAISE EXCEPTION 'Protected administrator account' USING ERRCODE='42501'; END IF;
IF s='legacy' THEN
LOCK TABLE public.orbit_allowed_emails IN SHARE ROW EXCLUSIVE MODE;
SELECT is_active,executive_role,role INTO old_active,old_role,old_persona FROM public.orbit_allowed_emails WHERE email=target FOR UPDATE;
ELSE
SELECT active,executive_role,persona INTO old_active,old_role,old_persona FROM orbit_tenant_internal.memberships WHERE subsidiary_id=p_subsidiary AND email=target FOR UPDATE;
END IF;
IF NOT FOUND OR old_active IS DISTINCT FROM p_expected_active THEN RAISE EXCEPTION 'Membership changed; refresh' USING ERRCODE='40001'; END IF;
IF old_role='ceo' THEN RAISE EXCEPTION 'L1 protected; controlled transfer required' USING ERRCODE='42501'; END IF;
next_active:=p_action='reinstate';
IF NOT next_active AND old_persona='admin' AND s='active' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN auth.users u ON u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL WHERE m.subsidiary_id=p_subsidiary AND m.email<>target AND m.active AND m.persona='admin' AND m.member_slot IS NOT NULL) THEN RAISE EXCEPTION 'Cannot remove last verified administrator' USING ERRCODE='42501'; END IF;
IF next_active AND s='active' AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN auth.users u ON u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL WHERE m.subsidiary_id=p_subsidiary AND m.email=target AND m.member_slot IS NOT NULL) THEN RAISE EXCEPTION 'Verified identity and member slot required'; END IF;
IF s='legacy' THEN UPDATE public.orbit_allowed_emails SET is_active=next_active,executive_role=CASE WHEN p_action='remove' THEN 'none' ELSE executive_role END WHERE email=target;
ELSE UPDATE orbit_tenant_internal.memberships SET active=next_active,executive_role=CASE WHEN p_action='remove' THEN NULL ELSE executive_role END WHERE subsidiary_id=p_subsidiary AND email=target; END IF;
INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'membership_'||p_action,jsonb_build_object('subsidiary_id',p_subsidiary,'email',target,'previous_active',old_active,'previous_role',old_role,'active',next_active));
RETURN jsonb_build_object('saved',true,'subsidiary_id',p_subsidiary,'active',next_active);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.manage_membership(uuid,text,boolean,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.manage_membership(uuid,text,boolean,text) TO authenticated;
CREATE FUNCTION public.orbit_manage_membership_v1(p_subsidiary uuid,p_email text,p_expected_active boolean,p_action text) RETURNS jsonb LANGUAGE sql SET search_path='' AS $$ SELECT orbit_tenant_internal.manage_membership(p_subsidiary,p_email,p_expected_active,p_action) $$;
REVOKE ALL ON FUNCTION public.orbit_manage_membership_v1(uuid,text,boolean,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_manage_membership_v1(uuid,text,boolean,text) TO authenticated;
COMMIT;