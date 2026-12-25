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
 IF p_action IS DISTINCT FROM 'save' OR admin IS NOT TRUE THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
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

CREATE OR REPLACE FUNCTION public.orbit_edition_settings_v1(p_subsidiary uuid,p_action text DEFAULT 'list',p_config jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE next_version integer; edition_name text; result jsonb;
BEGIN
 IF NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 IF p_action='list' THEN
  SELECT coalesce(jsonb_agg(jsonb_build_object('name',name,'version',version,'config',config) ORDER BY name,version DESC),'[]'::jsonb) INTO result FROM public.orbit_edition_library WHERE subsidiary_id=p_subsidiary;
  RETURN result;
 END IF;
 IF p_action IS DISTINCT FROM 'publish' OR p_config IS NULL OR public.orbit_edition_valid(p_config) IS NOT TRUE THEN RAISE EXCEPTION 'Invalid edition configuration' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
 IF NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 edition_name:=p_config->>'name';
 SELECT coalesce(max(version),0)+1 INTO next_version FROM public.orbit_edition_library WHERE subsidiary_id=p_subsidiary AND name=edition_name;
 INSERT INTO public.orbit_edition_library(subsidiary_id,name,version,config,created_by) VALUES(p_subsidiary,edition_name,next_version,p_config,auth.uid());
 PERFORM orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'organisation_edition_publish',jsonb_build_object('subsidiary_id',p_subsidiary,'name',edition_name,'version',next_version));
 RETURN jsonb_build_object('name',edition_name,'version',next_version);
END $$;
