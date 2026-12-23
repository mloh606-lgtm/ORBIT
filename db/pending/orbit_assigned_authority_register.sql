-- Pending coordinated cutover: do NOT apply until UI, all legacy gates and security regressions pass.
CREATE FUNCTION orbit_tenant_internal.assigned_authority_register(p_action text,p_subsidiary uuid,p_email text,p_authority text,p_expected boolean,p_enabled boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE gate jsonb; actor text:=lower(auth.jwt()->>'email'); target text:=lower(btrim(p_email)); target_uid uuid; current_value boolean; result jsonb;
BEGIN
 gate:=orbit_tenant_internal.registry('list','{}');
 IF gate->>'can_manage' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin access required' USING ERRCODE='42501';END IF;
 IF p_action='list' THEN
  WITH candidates AS (
   SELECT s.id subsidiary_id,s.name subsidiary_name,s.status workspace_status,a.email,a.display_name,a.role persona,a.is_active active,u.id auth_user_id
   FROM orbit_tenant_internal.subsidiaries s CROSS JOIN public.orbit_allowed_emails a
   LEFT JOIN auth.users u ON lower(u.email)=a.email AND u.email_confirmed_at IS NOT NULL WHERE s.status='legacy'
   UNION ALL
   SELECT s.id,s.name,s.status,m.email,i.display_name,m.persona,m.active,u.id
   FROM orbit_tenant_internal.subsidiaries s JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id
   JOIN orbit_tenant_internal.identities i USING(email)
   LEFT JOIN auth.users u ON u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL
   WHERE s.status<>'legacy'
  )
  SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.subsidiary_name,x.display_name),'[]') INTO result FROM (
   SELECT c.subsidiary_id,c.subsidiary_name,c.workspace_status,c.email,c.display_name,c.persona,c.active,
   (c.auth_user_id IS NOT NULL) verified,
   (c.active AND c.persona<>'observer' AND c.auth_user_id IS NOT NULL AND (c.workspace_status='legacy' OR (c.workspace_status='active' AND EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=c.subsidiary_id AND w.activated_at IS NOT NULL)))) editable,
   coalesce((SELECT jsonb_object_agg(g.authority,true) FROM orbit_tenant_internal.assigned_authority g WHERE g.subsidiary_id=c.subsidiary_id AND g.email=c.email),'{}') authorities
   FROM candidates c
  ) x;
  RETURN jsonb_build_object('rows',result);
 END IF;
 IF p_action IS DISTINCT FROM 'set' OR p_authority IS NULL OR p_authority NOT IN ('foreward','executive_nudge','nudge_override','intray_submit') OR p_expected IS NULL OR p_enabled IS NULL OR target IS NULL THEN RAISE EXCEPTION 'Invalid authority command' USING ERRCODE='22023'; END IF;
 -- Serialise against member management; no changes to membership or activation.
 LOCK TABLE public.orbit_allowed_emails IN SHARE MODE;
 LOCK TABLE orbit_tenant_internal.memberships IN SHARE MODE;
 LOCK TABLE orbit_tenant_internal.assigned_authority IN SHARE ROW EXCLUSIVE MODE;
 -- Recheck the independently assigned Super Admin authority while locks are held.
 gate:=orbit_tenant_internal.registry('list','{}');
 IF gate->>'can_manage' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Verified Super Admin access required' USING ERRCODE='42501';END IF;
 SELECT u.id INTO target_uid FROM auth.users u JOIN orbit_tenant_internal.subsidiaries s ON s.id=p_subsidiary
 WHERE lower(u.email)=target AND u.email_confirmed_at IS NOT NULL AND
 ((s.status='legacy' AND EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=target AND a.is_active AND a.role<>'observer'))
 OR (s.status='active' AND EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=s.id AND w.activated_at IS NOT NULL)
 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=s.id AND m.email=target AND m.active AND m.persona<>'observer' AND m.member_slot IS NOT NULL AND i.auth_user_id=u.id)))
 FOR SHARE OF s,u;
 IF NOT FOUND THEN RAISE EXCEPTION 'Verified active non-observer member required' USING ERRCODE='42501';END IF;
 SELECT EXISTS(SELECT 1 FROM orbit_tenant_internal.assigned_authority g WHERE g.subsidiary_id=p_subsidiary AND g.email=target AND g.authority=p_authority) INTO current_value;
 IF current_value IS DISTINCT FROM p_expected THEN RAISE EXCEPTION 'Authority changed; refresh' USING ERRCODE='40001';END IF;
 IF p_enabled THEN
 INSERT INTO orbit_tenant_internal.assigned_authority(subsidiary_id,email,auth_user_id,authority,assigned_by) VALUES(p_subsidiary,target,target_uid,p_authority,actor)
 ON CONFLICT(subsidiary_id,email,authority) DO UPDATE SET auth_user_id=EXCLUDED.auth_user_id,assigned_by=EXCLUDED.assigned_by,assigned_at=now();
 ELSE DELETE FROM orbit_tenant_internal.assigned_authority WHERE subsidiary_id=p_subsidiary AND email=target AND authority=p_authority;
 END IF;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'assigned_authority_change',jsonb_build_object('subsidiary_id',p_subsidiary,'email',target,'authority',p_authority,'previous',p_expected,'enabled',p_enabled));
 RETURN jsonb_build_object('saved',true);
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.assigned_authority_register(text,uuid,text,text,boolean,boolean) FROM PUBLIC,anon,authenticated;
-- Public wrapper remains uninstalled until the coordinated cutover.
CREATE FUNCTION public.orbit_assigned_authority_v1(p_action text,p_subsidiary uuid DEFAULT NULL,p_email text DEFAULT NULL,p_authority text DEFAULT NULL,p_expected boolean DEFAULT NULL,p_enabled boolean DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SET search_path='' AS $$ SELECT orbit_tenant_internal.assigned_authority_register(p_action,p_subsidiary,p_email,p_authority,p_expected,p_enabled) $$;
REVOKE ALL ON FUNCTION public.orbit_assigned_authority_v1(text,uuid,text,text,boolean,boolean) FROM PUBLIC,anon,authenticated;
-- Inner gate verifies the caller on every operation. Only authenticated callers may invoke the wrapper.
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.assigned_authority_register(text,uuid,text,text,boolean,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_assigned_authority_v1(text,uuid,text,text,boolean,boolean) TO authenticated;

-- Coordinated cutover only: preserve observer read-only boundary while decoupling authority from administrator persona.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.has_assigned_authority(p_subsidiary uuid,p_authority text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT auth.uid() IS NOT NULL AND EXISTS (
 SELECT 1 FROM orbit_tenant_internal.assigned_authority g
 JOIN orbit_tenant_internal.authorized_workspaces() a ON a.subsidiary_id=g.subsidiary_id
 JOIN auth.users u ON u.id=g.auth_user_id AND lower(u.email)=g.email AND u.email_confirmed_at IS NOT NULL
 WHERE g.subsidiary_id=p_subsidiary AND g.authority=p_authority
 AND g.auth_user_id=auth.uid() AND g.email=lower(auth.jwt()->>'email')
 AND a.status IN ('legacy','active') AND a.persona<>'observer'
 );
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.has_assigned_authority(uuid,text) FROM PUBLIC,anon,authenticated;

-- Legacy account protection: staged, not installed. Existing member provisioning retained.
CREATE OR REPLACE FUNCTION public.orbit_manage_member(p_email text, p_member_slot smallint, p_role text, p_display_name text, p_is_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE normalized_email text; caller_email text; target public.orbit_allowed_emails%rowtype; caller_is_super boolean; w public.orbit_workspace%rowtype; mid text; colour text;
BEGIN
 lock table public.orbit_allowed_emails in share row exclusive mode;
 caller_email:=lower(auth.jwt()->>'email');
 IF auth.uid() IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=caller_email AND a.is_active AND a.role='admin'
 ) THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING errcode='42501'; END IF;
 normalized_email:=lower(btrim(coalesce(p_email,'')));
 IF length(normalized_email)>254 OR normalized_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
   RAISE EXCEPTION 'Enter a valid email address';
 END IF;
 IF p_member_slot IS NULL OR p_member_slot < 1 THEN
   RAISE EXCEPTION 'Member slot must be positive';
 END IF;
 IF p_role IS NULL OR p_role NOT IN ('admin','member','observer','lead','pm') THEN
   RAISE EXCEPTION 'Select a valid persona';
 END IF;
 IF p_is_active IS NULL THEN RAISE EXCEPTION 'Member status is required'; END IF;
 IF length(btrim(coalesce(p_display_name,''))) NOT BETWEEN 1 AND 80 THEN
   RAISE EXCEPTION 'Name must have 1 to 80 characters';
 END IF;
 IF normalized_email=caller_email AND (p_role<>'admin' OR NOT p_is_active) THEN
   RAISE EXCEPTION 'You cannot revoke your own administrator access';
 END IF;
 SELECT * INTO target FROM public.orbit_allowed_emails a WHERE a.email=normalized_email;
 caller_is_super:=coalesce(orbit_tenant_internal.registry('list','{}')->>'can_manage','false')='true';
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins WHERE email=normalized_email)
 AND (p_role<>'admin' OR NOT p_is_active OR target.member_slot IS DISTINCT FROM p_member_slot) THEN
 RAISE EXCEPTION 'Super Admin access and slot are protected' USING errcode='42501'; END IF;
 IF NOT caller_is_super AND EXISTS(SELECT 1 FROM orbit_tenant_internal.assigned_authority g JOIN orbit_tenant_internal.subsidiaries s ON s.id=g.subsidiary_id WHERE s.status='legacy' AND g.email=normalized_email)
 AND (target.role IS DISTINCT FROM p_role OR target.is_active IS DISTINCT FROM p_is_active OR target.member_slot IS DISTINCT FROM p_member_slot) THEN
 RAISE EXCEPTION 'Super Admin required to change authority holder access' USING errcode='42501'; END IF;
 IF EXISTS(
   SELECT 1 FROM public.orbit_allowed_emails a
   WHERE a.member_slot=p_member_slot AND a.email<>normalized_email
 ) THEN RAISE EXCEPTION 'That colour slot is already occupied'; END IF;
 INSERT INTO public.orbit_allowed_emails AS a(email,member_slot,role,display_name,is_active)
 VALUES(normalized_email,p_member_slot,p_role,btrim(p_display_name),p_is_active)
 ON CONFLICT(email) DO UPDATE
 SET member_slot=excluded.member_slot,role=excluded.role,
     display_name=excluded.display_name,is_active=excluded.is_active;
 -- Provision the corresponding durable member record before allowing the slot to sign in.
 SELECT * INTO w FROM public.orbit_workspace WHERE id='main' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace unavailable'; END IF;
 mid:='m'||p_member_slot;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(w.payload->'members') x WHERE x->>'id'=mid) THEN
   colour:=(ARRAY['#7762D9','#E8954F','#26A99B','#DE6C95','#4E8DD7','#997257','#527B72','#8D6EA0'])[(p_member_slot-1)%8+1];
   PERFORM public.orbit_write_workspace(w.revision,jsonb_set(w.payload,'{members}',w.payload->'members'||jsonb_build_array(jsonb_build_object('id',mid,'name',btrim(p_display_name),'color',colour))));
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.orbit_allowed_emails WHERE role='admin' AND is_active) THEN
   RAISE EXCEPTION 'At least one active administrator is required';
 END IF;
END $function$
;
CREATE OR REPLACE FUNCTION public.orbit_remove_member(p_email text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE normalized_email text;
BEGIN
 lock table public.orbit_allowed_emails in share row exclusive mode;
 IF auth.uid() IS NULL OR NOT EXISTS (
  SELECT 1 FROM public.orbit_allowed_emails a
  WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin'
 ) THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING errcode='42501'; END IF;
 normalized_email:=lower(btrim(coalesce(p_email,'')));
 IF normalized_email=lower(auth.jwt()->>'email') THEN
   RAISE EXCEPTION 'You cannot remove yourself';
 END IF;
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins WHERE email=normalized_email) THEN
 RAISE EXCEPTION 'Super Admin account cannot be removed here' USING errcode='42501'; END IF;
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.assigned_authority g JOIN orbit_tenant_internal.subsidiaries s ON s.id=g.subsidiary_id WHERE s.status='legacy' AND g.email=normalized_email)
 AND coalesce(orbit_tenant_internal.registry('list','{}')->>'can_manage','false')<>'true' THEN
 RAISE EXCEPTION 'Super Admin required to remove authority holder' USING errcode='42501'; END IF;
 DELETE FROM public.orbit_allowed_emails WHERE email=normalized_email;
 IF NOT EXISTS (SELECT 1 FROM public.orbit_allowed_emails WHERE role='admin' AND is_active) THEN
   RAISE EXCEPTION 'At least one active administrator is required';
 END IF;
END $function$
;
-- Retire designation mutation endpoint at coordinated cutover.
REVOKE EXECUTE ON FUNCTION public.orbit_set_executive_role(smallint,text) FROM PUBLIC,anon,authenticated;

-- Revoke grants on loss or change of the membership/identity binding.
-- Install only at coordinated cutover, after migration reconciliation.
CREATE FUNCTION orbit_tenant_internal.revoke_stale_assigned_authority()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='orbit_allowed_emails' THEN
  IF TG_OP='DELETE' THEN
   DELETE FROM orbit_tenant_internal.assigned_authority g USING orbit_tenant_internal.subsidiaries s WHERE g.subsidiary_id=s.id AND s.status='legacy' AND g.email=OLD.email;
  ELSIF NEW.email IS DISTINCT FROM OLD.email OR NEW.member_slot IS DISTINCT FROM OLD.member_slot OR NEW.is_active IS DISTINCT FROM OLD.is_active OR NEW.role='observer' THEN
   DELETE FROM orbit_tenant_internal.assigned_authority g USING orbit_tenant_internal.subsidiaries s WHERE g.subsidiary_id=s.id AND s.status='legacy' AND g.email=OLD.email;
  END IF;
 ELSIF TG_TABLE_NAME='memberships' THEN
  IF TG_OP='DELETE' THEN
   DELETE FROM orbit_tenant_internal.assigned_authority WHERE subsidiary_id=OLD.subsidiary_id AND email=OLD.email;
  ELSIF NEW.email IS DISTINCT FROM OLD.email OR NEW.subsidiary_id IS DISTINCT FROM OLD.subsidiary_id OR NEW.member_slot IS DISTINCT FROM OLD.member_slot OR NEW.active IS DISTINCT FROM OLD.active OR NEW.persona='observer' THEN
   DELETE FROM orbit_tenant_internal.assigned_authority WHERE subsidiary_id=OLD.subsidiary_id AND email=OLD.email;
  END IF;
 ELSIF TG_TABLE_NAME='identities' THEN
  IF TG_OP='DELETE' THEN
   DELETE FROM orbit_tenant_internal.assigned_authority WHERE email=OLD.email;
  ELSIF NEW.email IS DISTINCT FROM OLD.email OR NEW.auth_user_id IS DISTINCT FROM OLD.auth_user_id THEN
   DELETE FROM orbit_tenant_internal.assigned_authority WHERE email=OLD.email;
  END IF;
 ELSIF TG_TABLE_SCHEMA='auth' AND TG_TABLE_NAME='users' THEN
  IF NEW.email IS DISTINCT FROM OLD.email OR NEW.email_confirmed_at IS DISTINCT FROM OLD.email_confirmed_at THEN
   DELETE FROM orbit_tenant_internal.assigned_authority WHERE auth_user_id=OLD.id;
  END IF;
 END IF;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.revoke_stale_assigned_authority() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_revoke_legacy_authority AFTER UPDATE OR DELETE ON public.orbit_allowed_emails FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.revoke_stale_assigned_authority();
CREATE TRIGGER orbit_revoke_membership_authority AFTER UPDATE OR DELETE ON orbit_tenant_internal.memberships FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.revoke_stale_assigned_authority();
CREATE TRIGGER orbit_revoke_identity_authority AFTER UPDATE OR DELETE ON orbit_tenant_internal.identities FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.revoke_stale_assigned_authority();
CREATE TRIGGER orbit_revoke_auth_authority AFTER UPDATE OF email,email_confirmed_at ON auth.users FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.revoke_stale_assigned_authority();
