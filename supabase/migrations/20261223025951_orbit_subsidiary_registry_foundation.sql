-- Phase 1: tenant registry only. No existing business table or permission is changed.
CREATE SCHEMA IF NOT EXISTS orbit_tenant_internal;
REVOKE ALL ON SCHEMA orbit_tenant_internal FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA orbit_tenant_internal TO authenticated;
CREATE TABLE orbit_tenant_internal.subsidiaries(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 100),
 status text NOT NULL DEFAULT 'draft' CHECK(status IN ('legacy','draft')),
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX orbit_subsidiary_name_unique ON orbit_tenant_internal.subsidiaries(lower(btrim(name)));
CREATE UNIQUE INDEX orbit_one_legacy_subsidiary ON orbit_tenant_internal.subsidiaries(status) WHERE status='legacy';
CREATE TABLE orbit_tenant_internal.identities(
 email text PRIMARY KEY CHECK(email=lower(btrim(email)) AND length(email) BETWEEN 3 AND 254 AND position('@' in email)>1),
 display_name text NOT NULL CHECK(length(btrim(display_name)) BETWEEN 1 AND 100)
);
CREATE TABLE orbit_tenant_internal.super_admins(
 slot smallint PRIMARY KEY CHECK(slot IN (1,2)),
 email text NOT NULL UNIQUE REFERENCES orbit_tenant_internal.identities(email)
);
CREATE TABLE orbit_tenant_internal.memberships(
 subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id),
 email text NOT NULL REFERENCES orbit_tenant_internal.identities(email),
 persona text NOT NULL CHECK(persona IN ('member','observer','lead','pm','admin')),
 executive_role text CHECK(executive_role IN ('ceo','coo')),
 active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(subsidiary_id,email),
 CHECK(executive_role IS NULL OR persona <> 'observer')
);
CREATE UNIQUE INDEX orbit_one_ceo_per_subsidiary ON orbit_tenant_internal.memberships(subsidiary_id) WHERE active AND executive_role='ceo';
CREATE TABLE orbit_tenant_internal.audit(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, recorded_at timestamptz NOT NULL DEFAULT now(),
 actor text NOT NULL, action text NOT NULL, details jsonb NOT NULL
);
ALTER TABLE orbit_tenant_internal.subsidiaries ENABLE ROW LEVEL SECURITY;
ALTER TABLE orbit_tenant_internal.identities ENABLE ROW LEVEL SECURITY;
ALTER TABLE orbit_tenant_internal.super_admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE orbit_tenant_internal.memberships ENABLE ROW LEVEL SECURITY;
ALTER TABLE orbit_tenant_internal.audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA orbit_tenant_internal FROM PUBLIC,anon,authenticated;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA orbit_tenant_internal FROM PUBLIC,anon,authenticated;
INSERT INTO orbit_tenant_internal.subsidiaries(name,status)
 SELECT coalesce(nullif(btrim(organisation_name),''),nullif(btrim(workspace_name),''),'Existing Division'),'legacy'
 FROM public.orbit_organisation WHERE id=true;
INSERT INTO orbit_tenant_internal.identities(email,display_name)
 SELECT lower(email),coalesce(nullif(btrim(display_name),''),email) FROM public.orbit_allowed_emails;
INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,executive_role,active)
 SELECT s.id,lower(a.email),a.role,CASE WHEN a.executive_role IN ('ceo','coo') THEN a.executive_role ELSE NULL END,a.is_active
 FROM public.orbit_allowed_emails a CROSS JOIN orbit_tenant_internal.subsidiaries s WHERE s.status='legacy';
-- Only the database operator may initialise/replace both Super Admin appointments atomically.
-- The administrative RPC cannot elevate anyone, cannot activate a draft, and cannot change the legacy workspace.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.registry(p_action text,p_details jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='3s'
AS $$
DECLARE actor text:=lower(auth.jwt()->>'email'); is_super boolean; s uuid; target text; display text; persona text; exec_role text; active boolean; total int;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.orbit_allowed_emails a WHERE a.email=actor AND a.is_active AND a.role='admin') THEN
 RAISE EXCEPTION 'Administrator access required' USING ERRCODE='42501'; END IF;
 SELECT count(*) INTO total FROM orbit_tenant_internal.super_admins sa JOIN public.orbit_allowed_emails a ON a.email=sa.email AND a.is_active AND a.role='admin';
 is_super:=total=2 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.super_admins WHERE email=actor);
 IF p_action='list' THEN
 IF NOT is_super THEN RETURN jsonb_build_object('ready',false,'super_admin_count',total,'can_manage',false); END IF;
 RETURN jsonb_build_object('ready',true,'can_manage',true,'super_admin_count',total,
 'subsidiaries',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.status DESC,x.name),'[]'::jsonb) FROM orbit_tenant_internal.subsidiaries x),
 'memberships',(SELECT coalesce(jsonb_agg(jsonb_build_object('subsidiary_id',m.subsidiary_id,'email',m.email,'display_name',i.display_name,'persona',m.persona,'executive_role',m.executive_role,'active',m.active) ORDER BY i.display_name),'[]'::jsonb) FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email)));
 END IF;
 IF NOT is_super THEN RAISE EXCEPTION 'Two confirmed Super Admins required' USING ERRCODE='42501'; END IF;
 IF p_action='create' THEN
 INSERT INTO orbit_tenant_internal.subsidiaries(name) VALUES(btrim(p_details->>'name')) RETURNING id INTO s;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'create_draft',jsonb_build_object('subsidiary_id',s));
 RETURN jsonb_build_object('id',s);
 ELSIF p_action='membership' THEN
 s:=(p_details->>'subsidiary_id')::uuid; target:=lower(btrim(p_details->>'email')); display:=btrim(p_details->>'display_name'); persona:=p_details->>'persona'; exec_role:=nullif(p_details->>'executive_role',''); active:=(p_details->>'active')::boolean;
 IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries WHERE id=s AND status='draft') THEN RAISE EXCEPTION 'Only draft subsidiary memberships can be changed here' USING ERRCODE='42501'; END IF;
 INSERT INTO orbit_tenant_internal.identities(email,display_name) VALUES(target,display) ON CONFLICT(email) DO NOTHING;
 INSERT INTO orbit_tenant_internal.memberships(subsidiary_id,email,persona,executive_role,active) VALUES(s,target,persona,exec_role,active)
 ON CONFLICT(subsidiary_id,email) DO UPDATE SET persona=EXCLUDED.persona,executive_role=EXCLUDED.executive_role,active=EXCLUDED.active;
 INSERT INTO orbit_tenant_internal.audit(actor,action,details) VALUES(actor,'draft_membership',jsonb_build_object('subsidiary_id',s,'email',target,'persona',persona,'executive_role',exec_role,'active',active));
 RETURN jsonb_build_object('saved',true);
 END IF;
 RAISE EXCEPTION 'Unknown registry action' USING ERRCODE='22023';
END;
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.registry(text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.registry(text,jsonb) TO authenticated;
CREATE OR REPLACE FUNCTION public.orbit_subsidiary_registry(p_action text,p_details jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.registry(p_action,p_details)$$;
REVOKE ALL ON FUNCTION public.orbit_subsidiary_registry(text,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_subsidiary_registry(text,jsonb) TO authenticated;
