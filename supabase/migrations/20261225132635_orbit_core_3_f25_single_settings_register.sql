-- One physical settings register. Preserve the original singleton as an inaccessible historical archive.
ALTER TABLE public.orbit_organisation SET SCHEMA orbit_tenant_internal;
ALTER TABLE orbit_tenant_internal.orbit_organisation RENAME TO organisation_legacy_archive;
ALTER TABLE orbit_tenant_internal.organisation_legacy_archive DISABLE TRIGGER USER;
REVOKE ALL ON TABLE orbit_tenant_internal.organisation_legacy_archive FROM PUBLIC,anon,authenticated,service_role;
REVOKE SELECT(id,organisation_name,workspace_name,business_type,revision,updated_at,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config),UPDATE(organisation_name,workspace_name,business_type,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config) ON TABLE orbit_tenant_internal.organisation_legacy_archive FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.orbit_organisation_settings_v1(p_subsidiary uuid,p_action text DEFAULT 'read',p_revision bigint DEFAULT NULL,p_profile jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE s orbit_tenant_internal.subsidiaries%ROWTYPE; actor text; admin boolean; next_profile jsonb; current_profile jsonb; payload jsonb;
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
 SELECT * INTO s FROM orbit_tenant_internal.subsidiaries WHERE id=p_subsidiary FOR UPDATE;
 IF NOT FOUND OR NOT orbit_tenant_internal.organisation_settings_admin(p_subsidiary) THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
 current_profile:=s.organisation_profile;
 IF (current_profile->>'revision')::bigint IS DISTINCT FROM p_revision THEN RAISE EXCEPTION 'Profile changed. Reload before saving.' USING ERRCODE='40001'; END IF;
 next_profile:=p_profile||jsonb_build_object('revision',p_revision+1,'updated_at',now());
 IF NOT orbit_tenant_internal.valid_organisation_profile(next_profile) THEN RAISE EXCEPTION 'Invalid organisation configuration' USING ERRCODE='22023'; END IF;
 IF next_profile->>'base_currency' IS DISTINCT FROM current_profile->>'base_currency' THEN
  IF s.status='legacy' THEN
   SELECT w.payload INTO payload FROM public.orbit_workspace w WHERE w.id='main' FOR UPDATE;
  ELSE
   SELECT w.payload INTO payload FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=p_subsidiary AND w.activated_at IS NOT NULL FOR UPDATE;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'Workspace not activated' USING ERRCODE='42501'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(payload->'customers','[]'::jsonb)) c CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(c->'opportunities')='array' THEN c->'opportunities' ELSE '[]'::jsonb END) o WHERE o ? 'estimatedValue') THEN RAISE EXCEPTION 'Base currency cannot change while valued opportunities exist. Currency migration is required.'; END IF;
 END IF;
 UPDATE orbit_tenant_internal.subsidiaries SET organisation_profile=next_profile WHERE id=p_subsidiary;
 PERFORM orbit_tenant_internal.record_subsidiary_audit(actor,'organisation_profile_save',jsonb_build_object('subsidiary_id',p_subsidiary,'prior_revision',p_revision,'revision',(next_profile->>'revision')::bigint));
 RETURN next_profile||jsonb_build_object('subsidiary_id',p_subsidiary);
END $$;
-- Transitional read/write SQL view for already-deployed clients; no second store or business rules.
CREATE VIEW public.orbit_organisation WITH (security_barrier=true) AS
SELECT true id,r.organisation_name,r.workspace_name,r.business_type,r.revision,r.updated_at,r.customer_label,r.project_label,r.activity_label,r.skin_id,r.base_currency,r.pipeline_config
FROM orbit_tenant_internal.subsidiaries s CROSS JOIN LATERAL jsonb_to_record(public.orbit_organisation_settings_v1(s.id,'read')) AS r(organisation_name text, workspace_name text,business_type text,revision bigint,updated_at timestamptz,customer_label text,project_label text,activity_label text,skin_id text,base_currency text,pipeline_config jsonb)
WHERE s.status='legacy' AND s.name='NexPipo';
REVOKE ALL ON public.orbit_organisation FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON public.orbit_organisation TO authenticated;
GRANT UPDATE(organisation_name,workspace_name,business_type,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config) ON public.orbit_organisation TO authenticated;
CREATE FUNCTION orbit_tenant_internal.legacy_organisation_view_update()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; saved jsonb;
BEGIN
 SELECT id INTO STRICT sid FROM orbit_tenant_internal.subsidiaries WHERE status='legacy' AND name='NexPipo';
 IF NEW.id IS DISTINCT FROM OLD.id OR NEW.revision IS DISTINCT FROM OLD.revision OR NEW.updated_at IS DISTINCT FROM OLD.updated_at THEN RAISE EXCEPTION 'Protected profile identity or revision' USING ERRCODE='42501'; END IF;
 saved:=public.orbit_organisation_settings_v1(sid,'save',OLD.revision,to_jsonb(NEW)-ARRAY['id','revision','updated_at']);
 NEW.revision:=(saved->>'revision')::bigint; NEW.updated_at:=(saved->>'updated_at')::timestamptz;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.legacy_organisation_view_update() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER legacy_organisation_view_update INSTEAD OF UPDATE ON public.orbit_organisation FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.legacy_organisation_view_update();
NOTIFY pgrst,'reload schema';