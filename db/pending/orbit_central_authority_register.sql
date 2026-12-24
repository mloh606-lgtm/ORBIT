-- Central Group Super Admin register for subsidiary authority. Protect original legacy L1.
BEGIN;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.executive_kit(p_action text, p_subsidiary uuid, p_email text, p_expected_role text, p_role text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
DECLARE gate jsonb; actor text:=lower(auth.jwt()->>'email'); target_sub record; target_member record; target text:=lower(btrim(p_email)); old_role text; can_legacy boolean; result jsonb;
BEGIN
 gate:=orbit_tenant_internal.registry('list','{}');
 IF gate->>'can_manage' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin access required' USING ERRCODE='42501';END IF;
 -- The verified Group Super Admin gate authorises this register. The original legacy L1 remains protected.
 can_legacy:=true;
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
   IF p_role='ceo' OR p_expected_role='ceo' THEN RAISE EXCEPTION 'Legacy L1 access is protected; use a controlled transfer to change it' USING ERRCODE='42501';END IF;
   -- Serialize assignment changes and reverify the Group administration gate.
   LOCK TABLE public.orbit_allowed_emails IN SHARE ROW EXCLUSIVE MODE;
   IF (orbit_tenant_internal.registry('list','{}')->>'can_manage') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin access required' USING ERRCODE='42501'; END IF;
   SELECT a.member_slot,coalesce(a.executive_role,'none') AS executive_role INTO target_member FROM public.orbit_allowed_emails a WHERE a.email=target AND a.is_active AND a.role='admin';
   IF NOT FOUND THEN RAISE EXCEPTION 'Eligible administrator required' USING ERRCODE='42501';END IF;
   IF target_member.executive_role IS DISTINCT FROM p_expected_role THEN RAISE EXCEPTION 'ORBIT_APPOINTMENT_CONFLICT' USING ERRCODE='40001';END IF;
   UPDATE public.orbit_allowed_emails SET executive_role=p_role WHERE email=target AND member_slot=target_member.member_slot AND executive_role=p_expected_role AND executive_role<>'ceo' AND is_active AND role='admin';
   IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_APPOINTMENT_CONFLICT' USING ERRCODE='40001'; END IF;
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
END $function$
;
COMMIT;
