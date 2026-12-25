CREATE FUNCTION orbit_tenant_internal.default_organisation_profile(p_name text)
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT jsonb_build_object('organisation_name',p_name,'workspace_name',left(p_name,60),'business_type','','customer_label','Customers','project_label','Projects','activity_label','Activities','skin_id','classic','base_currency','MYR','pipeline_config','{"Lead":{"label":"Lead","weight":10},"Qualified":{"label":"Qualified","weight":30},"Proposal":{"label":"Proposal","weight":50},"Negotiation":{"label":"Negotiation","weight":80},"Won":{"label":"Won","weight":100},"Lost":{"label":"Lost","weight":0}}'::jsonb,'revision',1,'updated_at',now())
$$;
CREATE FUNCTION orbit_tenant_internal.valid_organisation_profile(p jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT coalesce(jsonb_typeof(p)='object' AND jsonb_typeof(p->'organisation_name')='string' AND jsonb_typeof(p->'workspace_name')='string' AND jsonb_typeof(p->'business_type')='string' AND jsonb_typeof(p->'customer_label')='string' AND jsonb_typeof(p->'project_label')='string' AND jsonb_typeof(p->'activity_label')='string' AND jsonb_typeof(p->'skin_id')='string' AND jsonb_typeof(p->'base_currency')='string' AND jsonb_typeof(p->'updated_at')='string' AND jsonb_typeof(p->'revision')='number' AND jsonb_typeof(p->'pipeline_config')='object' AND revision>0 AND updated_at IS NOT NULL AND
 ((((char_length(btrim(activity_label)) >= 1) AND (char_length(btrim(activity_label)) <= 32)))) IS TRUE
 AND (((base_currency = ANY (ARRAY['MYR'::text, 'SGD'::text, 'USD'::text, 'EUR'::text, 'GBP'::text, 'AUD'::text, 'JPY'::text, 'CNY'::text, 'HKD'::text, 'THB'::text, 'IDR'::text, 'INR'::text, 'PHP'::text, 'VND'::text, 'NZD'::text, 'CAD'::text, 'CHF'::text, 'AED'::text, 'SAR'::text, 'KRW'::text, 'TWD'::text])))) IS TRUE
 AND (((char_length(business_type) <= 100))) IS TRUE
 AND ((((char_length(btrim(customer_label)) >= 1) AND (char_length(btrim(customer_label)) <= 32)))) IS TRUE
 AND (((char_length(organisation_name) <= 100))) IS TRUE
 AND (((((jsonb_typeof(((pipeline_config -> 'Lead'::text) -> 'label'::text)) = 'string'::text) AND ((char_length(btrim(((pipeline_config -> 'Lead'::text) ->> 'label'::text))) >= 1) AND (char_length(btrim(((pipeline_config -> 'Lead'::text) ->> 'label'::text))) <= 32)) AND (jsonb_typeof(((pipeline_config -> 'Lead'::text) -> 'weight'::text)) = 'number'::text) AND (((((pipeline_config -> 'Lead'::text) ->> 'weight'::text))::numeric >= (0)::numeric) AND ((((pipeline_config -> 'Lead'::text) ->> 'weight'::text))::numeric <= (100)::numeric)) AND (jsonb_typeof(((pipeline_config -> 'Qualified'::text) -> 'label'::text)) = 'string'::text) AND ((char_length(btrim(((pipeline_config -> 'Qualified'::text) ->> 'label'::text))) >= 1) AND (char_length(btrim(((pipeline_config -> 'Qualified'::text) ->> 'label'::text))) <= 32)) AND (jsonb_typeof(((pipeline_config -> 'Qualified'::text) -> 'weight'::text)) = 'number'::text) AND (((((pipeline_config -> 'Qualified'::text) ->> 'weight'::text))::numeric >= (0)::numeric) AND ((((pipeline_config -> 'Qualified'::text) ->> 'weight'::text))::numeric <= (100)::numeric)) AND (jsonb_typeof(((pipeline_config -> 'Proposal'::text) -> 'label'::text)) = 'string'::text) AND ((char_length(btrim(((pipeline_config -> 'Proposal'::text) ->> 'label'::text))) >= 1) AND (char_length(btrim(((pipeline_config -> 'Proposal'::text) ->> 'label'::text))) <= 32)) AND (jsonb_typeof(((pipeline_config -> 'Proposal'::text) -> 'weight'::text)) = 'number'::text) AND (((((pipeline_config -> 'Proposal'::text) ->> 'weight'::text))::numeric >= (0)::numeric) AND ((((pipeline_config -> 'Proposal'::text) ->> 'weight'::text))::numeric <= (100)::numeric)) AND (jsonb_typeof(((pipeline_config -> 'Negotiation'::text) -> 'label'::text)) = 'string'::text) AND ((char_length(btrim(((pipeline_config -> 'Negotiation'::text) ->> 'label'::text))) >= 1) AND (char_length(btrim(((pipeline_config -> 'Negotiation'::text) ->> 'label'::text))) <= 32)) AND (jsonb_typeof(((pipeline_config -> 'Negotiation'::text) -> 'weight'::text)) = 'number'::text) AND (((((pipeline_config -> 'Negotiation'::text) ->> 'weight'::text))::numeric >= (0)::numeric) AND ((((pipeline_config -> 'Negotiation'::text) ->> 'weight'::text))::numeric <= (100)::numeric)) AND (jsonb_typeof(((pipeline_config -> 'Won'::text) -> 'label'::text)) = 'string'::text) AND ((char_length(btrim(((pipeline_config -> 'Won'::text) ->> 'label'::text))) >= 1) AND (char_length(btrim(((pipeline_config -> 'Won'::text) ->> 'label'::text))) <= 32)) AND (jsonb_typeof(((pipeline_config -> 'Won'::text) -> 'weight'::text)) = 'number'::text) AND ((((pipeline_config -> 'Won'::text) ->> 'weight'::text))::numeric = (100)::numeric) AND (jsonb_typeof(((pipeline_config -> 'Lost'::text) -> 'label'::text)) = 'string'::text) AND ((char_length(btrim(((pipeline_config -> 'Lost'::text) ->> 'label'::text))) >= 1) AND (char_length(btrim(((pipeline_config -> 'Lost'::text) ->> 'label'::text))) <= 32)) AND (jsonb_typeof(((pipeline_config -> 'Lost'::text) -> 'weight'::text)) = 'number'::text) AND ((((pipeline_config -> 'Lost'::text) ->> 'weight'::text))::numeric = (0)::numeric)) IS TRUE))) IS TRUE
 AND ((((char_length(btrim(project_label)) >= 1) AND (char_length(btrim(project_label)) <= 32)))) IS TRUE
 AND ((((char_length(btrim(workspace_name)) >= 1) AND (char_length(btrim(workspace_name)) <= 60)))) IS TRUE,false)
 FROM jsonb_to_record(p) AS r(organisation_name text,workspace_name text,business_type text,customer_label text,project_label text,activity_label text,skin_id text,base_currency text,pipeline_config jsonb,revision bigint,updated_at timestamptz)
$$;
UPDATE orbit_tenant_internal.subsidiaries SET organisation_profile=orbit_tenant_internal.default_organisation_profile(name) WHERE status <> 'legacy' AND organisation_profile='{}'::jsonb;
ALTER TABLE orbit_tenant_internal.subsidiaries ADD CONSTRAINT universal_organisation_profile_valid CHECK (orbit_tenant_internal.valid_organisation_profile(organisation_profile));
CREATE FUNCTION orbit_tenant_internal.initialise_organisation_profile()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF NEW.organisation_profile='{}'::jsonb THEN NEW.organisation_profile:=orbit_tenant_internal.default_organisation_profile(NEW.name); END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER orbit_initialise_organisation_profile BEFORE INSERT ON orbit_tenant_internal.subsidiaries FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.initialise_organisation_profile();
CREATE FUNCTION public.orbit_organisation_settings_v1(p_subsidiary uuid,p_action text DEFAULT 'read',p_revision bigint DEFAULT NULL,p_profile jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='5s' AS $$
DECLARE s orbit_tenant_internal.subsidiaries%ROWTYPE; actor text; admin boolean; next_profile jsonb; current_profile jsonb; payload jsonb; oldrow public.orbit_organisation%ROWTYPE; n public.orbit_organisation%ROWTYPE;
BEGIN
 SELECT lower(u.email) INTO actor FROM auth.users u WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND lower(u.email)=lower(auth.jwt()->>'email');
 IF actor IS NULL THEN RAISE EXCEPTION 'Verified workspace membership required' USING ERRCODE='42501'; END IF;
 SELECT w.persona='admin' INTO admin FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary;
 IF NOT FOUND THEN RAISE EXCEPTION 'Workspace settings access denied' USING ERRCODE='42501'; END IF;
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
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary AND w.persona='admin') THEN RAISE EXCEPTION 'Workspace administrator required' USING ERRCODE='42501'; END IF;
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
REVOKE ALL ON FUNCTION orbit_tenant_internal.default_organisation_profile(text),orbit_tenant_internal.valid_organisation_profile(jsonb),orbit_tenant_internal.initialise_organisation_profile() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.orbit_organisation_settings_v1(uuid,text,bigint,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_organisation_settings_v1(uuid,text,bigint,jsonb) TO authenticated;