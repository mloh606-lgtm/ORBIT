CREATE OR REPLACE FUNCTION orbit_tenant_internal.default_organisation_profile(p_name text)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT jsonb_build_object('organisation_name',p_name,'workspace_name','ORBIT','business_type','','customer_label','Customers','project_label','Projects','activity_label','Activities','skin_id','classic','base_currency','MYR','pipeline_config','{"Lead":{"label":"Lead","weight":10},"Qualified":{"label":"Qualified","weight":30},"Proposal":{"label":"Proposal","weight":50},"Negotiation":{"label":"Negotiation","weight":80},"Won":{"label":"Won","weight":100},"Lost":{"label":"Lost","weight":0}}'::jsonb,'revision',1,'updated_at',now())
$$;

UPDATE orbit_tenant_internal.subsidiaries SET organisation_profile=jsonb_set(organisation_profile,'{workspace_name}','"ORBIT"') WHERE status<>'legacy' AND (organisation_profile->>'revision')::bigint=1 AND organisation_profile->>'workspace_name'=left(name,60);
CREATE FUNCTION orbit_tenant_internal.organisation_settings_admin(p_subsidiary uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM auth.users u WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND lower(u.email)=lower(auth.jwt()->>'email'))
 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND ((s.status='legacy' AND s.name='NexPipo') OR (s.status='active' AND EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=s.id AND w.activated_at IS NOT NULL))))
 AND (EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary AND w.persona='admin')
 OR (EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins sa JOIN orbit_tenant_internal.memberships a ON a.email=sa.email JOIN orbit_tenant_internal.subsidiaries ss ON ss.id=a.subsidiary_id JOIN orbit_tenant_internal.identities i ON i.email=a.email WHERE ss.name='NexPipo' AND sa.email=lower(auth.jwt()->>'email') AND a.active AND a.persona='admin' AND i.auth_user_id=auth.uid())
 AND (SELECT count(*) FROM orbit_tenant_internal.super_admins sa JOIN orbit_tenant_internal.memberships a ON a.email=sa.email JOIN orbit_tenant_internal.subsidiaries ss ON ss.id=a.subsidiary_id WHERE ss.name='NexPipo' AND a.active AND a.persona='admin')=2))
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.organisation_settings_admin(uuid) FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.orbit_organisation_settings_v1(p_subsidiary uuid,p_action text DEFAULT 'read',p_revision bigint DEFAULT NULL,p_profile jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE s orbit_tenant_internal.subsidiaries%ROWTYPE; actor text; admin boolean; next_profile jsonb; current_profile jsonb; payload jsonb; oldrow public.orbit_organisation%ROWTYPE; n public.orbit_organisation%ROWTYPE;
BEGIN
 SELECT lower(u.email) INTO actor FROM auth.users u WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND lower(u.email)=lower(auth.jwt()->>'email');
 IF actor IS NULL THEN RAISE EXCEPTION 'Verified workspace membership required' USING ERRCODE='42501'; END IF;
 admin:=orbit_tenant_internal.organisation_settings_admin(p_subsidiary);
 IF NOT admin AND NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary) THEN RAISE EXCEPTION 'Workspace settings access denied' USING ERRCODE='42501'; END IF;
 IF p_action='read' THEN
  SELECT organisation_profile INTO current_profile FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary;
  RETURN current_profile||jsonb_build_object('subsidiary_id',p_subsidiary);
 END IF;
 IF p_action<>'save' OR admin IS NOT TRUE THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 IF p_revision IS NULL OR p_profile IS NULL OR jsonb_typeof(p_profile)<>'object' OR NOT (p_profile ?& ARRAY['organisation_name','workspace_name','business_type','customer_label','project_label','activity_label','skin_id','base_currency','pipeline_config']) OR (p_profile-ARRAY['organisation_name','workspace_name','business_type','customer_label','project_label','activity_label','skin_id','base_currency','pipeline_config'])<>'{}'::jsonb THEN RAISE EXCEPTION 'Invalid configuration fields' USING ERRCODE='22023'; END IF;
 -- Keep legacy lock order (singleton then subsidiary) until the existing client is retired.
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary AND status='legacy') THEN
  SELECT * INTO oldrow FROM public.orbit_organisation WHERE id FOR UPDATE;
 END IF;
 SELECT * INTO s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
 IF NOT FOUND OR NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 current_profile:=s.organisation_profile;
 IF (current_profile->>'revision')::bigint IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'Profile changed. Reload before saving.' USING ERRCODE='40001'; END IF;
 next_profile:=p_profile||jsonb_build_object('revision',p_revision+1,'updated_at',now());
 IF NOT orbit_tenant_internal.valid_organisation_profile(next_profile) THEN RAISE EXCEPTION 'Invalid organisation configuration' USING ERRCODE='22023'; END IF;
 SELECT * INTO n FROM jsonb_populate_record(NULL::public.orbit_organisation,next_profile);
 IF s.status='legacy' THEN
  UPDATE public.orbit_organisation SET organisation_name=n.organisation_name,workspace_name=n.workspace_name,business_type=n.business_type,customer_label=n.customer_label,project_label=n.project_label,activity_label=n.activity_label,skin_id=n.skin_id,base_currency=n.base_currency,pipeline_config=n.pipeline_config WHERE id AND revision=p_revision RETURNING * INTO oldrow;
  IF NOT FOUND THEN RAISE EXCEPTION 'Profile changed. Reload before saving.' USING ERRCODE='40001'; END IF;
  next_profile:=to_jsonb(oldrow)-'id';
 ELSE
  SELECT w.payload INTO payload FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=p_subsidiary AND w.activated_at IS NOT NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Workspace not activated' USING ERRCODE='42501'; END IF;
  IF n.base_currency IS DISTINCT FROM current_profile->>'base_currency' AND EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(payload->'customers','[]'::jsonb)) c CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(c->'opportunities')='array' THEN c->'opportunities' ELSE '[]'::jsonb END) o WHERE o ? 'estimatedValue') THEN RAISE EXCEPTION 'Base currency cannot change while valued opportunities exist. Currency migration is required.'; END IF;
  UPDATE orbit_tenant_internal.subsidiaries SET organisation_profile=next_profile WHERE id=p_subsidiary;
 END IF;
 PERFORM orbit_tenant_internal.record_subsidiary_audit(actor,'organisation_profile_save',jsonb_build_object('subsidiary_id',p_subsidiary,'prior_revision',p_revision,'revision',(next_profile->>'revision')::bigint));
 RETURN next_profile||jsonb_build_object('subsidiary_id',p_subsidiary);
END $$;

ALTER TABLE public.orbit_edition_library ADD COLUMN subsidiary_id uuid REFERENCES orbit_tenant_internal.subsidiaries(id);
UPDATE public.orbit_edition_library SET subsidiary_id=(SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy' AND name='NexPipo');
ALTER TABLE public.orbit_edition_library ALTER COLUMN subsidiary_id SET NOT NULL;
CREATE FUNCTION orbit_tenant_internal.legacy_edition_scope() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$ SELECT id FROM orbit_tenant_internal.subsidiaries WHERE status='legacy' AND name='NexPipo' $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.legacy_edition_scope() FROM PUBLIC,anon,authenticated;
-- A compatibility default for legacy clients; only their original scope is visible via direct policies.
ALTER TABLE public.orbit_edition_library ALTER COLUMN subsidiary_id SET DEFAULT 'e572a86b-aba4-422f-b404-2d28f30eb324'::uuid;
ALTER TABLE public.orbit_edition_library DROP CONSTRAINT orbit_edition_library_pkey, ADD PRIMARY KEY(subsidiary_id,name,version);
ALTER POLICY edition_read ON public.orbit_edition_library USING (subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid AND auth.uid() IS NOT NULL AND EXISTS(SELECT 1 FROM public.orbit_canonical_account_v1 a WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin'));
ALTER POLICY edition_insert ON public.orbit_edition_library WITH CHECK (subsidiary_id='e572a86b-aba4-422f-b404-2d28f30eb324'::uuid AND auth.uid() IS NOT NULL AND created_by=auth.uid() AND EXISTS(SELECT 1 FROM public.orbit_canonical_account_v1 a WHERE a.email=lower(auth.jwt()->>'email') AND a.is_active AND a.role='admin'));
CREATE FUNCTION public.orbit_edition_settings_v1(p_subsidiary uuid,p_action text DEFAULT 'list',p_config jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE next_version integer; edition_name text; result jsonb;
BEGIN
 IF NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('name',name,'version',version,'config',config) ORDER BY name,version DESC),'[]'::jsonb) INTO result FROM public.orbit_edition_library WHERE subsidiary_id=p_subsidiary;
  RETURN result;
 END IF;
 IF p_action IS DISTINCT FROM 'publish' OR p_config IS NULL OR NOT public.orbit_edition_valid(p_config) THEN RAISE EXCEPTION 'Invalid edition configuration' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
 IF NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 edition_name:=p_config->>'name';
 SELECT coalesce(max(version),0)+1 INTO next_version FROM public.orbit_edition_library WHERE subsidiary_id=p_subsidiary AND name=edition_name;
 INSERT INTO public.orbit_edition_library(subsidiary_id,name,version,config,created_by) VALUES(p_subsidiary,edition_name,next_version,p_config,auth.uid());
 PERFORM orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'organisation_edition_publish',jsonb_build_object('subsidiary_id',p_subsidiary,'name',edition_name,'version',next_version));
 RETURN jsonb_build_object('name',edition_name,'version',next_version);
END $$;
REVOKE ALL ON FUNCTION public.orbit_edition_settings_v1(uuid,text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_edition_settings_v1(uuid,text,jsonb) TO authenticated;