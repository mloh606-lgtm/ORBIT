-- Phase 2A. Explicit tenant read boundary. No live legacy data is moved and no drafts are activated.
ALTER TABLE orbit_tenant_internal.subsidiaries DROP CONSTRAINT subsidiaries_status_check;
ALTER TABLE orbit_tenant_internal.subsidiaries ADD CONSTRAINT subsidiaries_status_check CHECK(status IN ('legacy','draft','active'));
CREATE TABLE orbit_tenant_internal.workspace_snapshots(
 subsidiary_id uuid PRIMARY KEY REFERENCES orbit_tenant_internal.subsidiaries(id),
 revision bigint NOT NULL DEFAULT 0 CHECK(revision>=0),
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object' AND jsonb_typeof(payload->'activities')='array' AND jsonb_typeof(payload->'members')='array'),
 updated_at timestamptz NOT NULL DEFAULT now(),
 activated_at timestamptz
);
ALTER TABLE orbit_tenant_internal.workspace_snapshots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.workspace_snapshots FROM PUBLIC,anon,authenticated;
-- Bind new operational identities to verified Supabase user UUIDs before activation.
ALTER TABLE orbit_tenant_internal.identities ADD COLUMN auth_user_id uuid UNIQUE;
-- Isolated payload is never copied from public.orbit_workspace.
CREATE FUNCTION orbit_tenant_internal.empty_workspace() RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path='' AS $$
SELECT '{"version":2,"members":[{"id":"m1","name":"Member 1","color":"#7762D9"},{"id":"m2","name":"Member 2","color":"#E8954F"},{"id":"m3","name":"Member 3","color":"#26A99B"},{"id":"m4","name":"Member 4","color":"#DE6C95"},{"id":"m5","name":"Member 5","color":"#4E8DD7"}],"customers":[],"activities":[],"notes":[],"sprints":[],"activeUserId":"m1","isSample":false}'::jsonb
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.empty_workspace() FROM PUBLIC,anon,authenticated;
INSERT INTO orbit_tenant_internal.workspace_snapshots(subsidiary_id,payload)
SELECT id,orbit_tenant_internal.empty_workspace() FROM orbit_tenant_internal.subsidiaries WHERE status='draft';
CREATE FUNCTION orbit_tenant_internal.provision_workspace() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.status='draft' THEN INSERT INTO orbit_tenant_internal.workspace_snapshots(subsidiary_id,payload) VALUES(NEW.id,orbit_tenant_internal.empty_workspace());END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.provision_workspace() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_provision_draft_workspace AFTER INSERT ON orbit_tenant_internal.subsidiaries FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.provision_workspace();
-- Internal authorization. Legacy access continues to use the live allowlist (not the stale registry seed).
-- New tenants require BOTH activation flags, explicit active membership, and a bound authenticated identity.
-- Super Admin alone does not imply operational access.
CREATE FUNCTION orbit_tenant_internal.authorized_workspaces()
RETURNS TABLE(subsidiary_id uuid, name text, status text, persona text, executive_role text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT s.id,s.name,s.status,a.role,a.executive_role
 FROM orbit_tenant_internal.subsidiaries s JOIN public.orbit_allowed_emails a ON s.status='legacy'
 WHERE auth.uid() IS NOT NULL AND a.email=lower(auth.jwt()->>'email') AND a.is_active
 UNION ALL
 SELECT s.id,s.name,s.status,m.persona,m.executive_role
 FROM orbit_tenant_internal.subsidiaries s JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=s.id AND w.activated_at IS NOT NULL
 JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id AND m.active
 JOIN orbit_tenant_internal.identities i ON i.email=m.email
 WHERE s.status='active' AND auth.uid() IS NOT NULL AND i.auth_user_id=auth.uid() AND i.email=lower(auth.jwt()->>'email')
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.authorized_workspaces() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.directory() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.name),'[]'::jsonb) FROM orbit_tenant_internal.authorized_workspaces() a
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.directory() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.directory() TO authenticated;
CREATE FUNCTION public.orbit_workspace_directory_v1() RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.directory()$$;
REVOKE ALL ON FUNCTION public.orbit_workspace_directory_v1() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_workspace_directory_v1() TO authenticated;
-- No implicit workspace and no fallthrough to NexPipo after a denied or unknown identifier.
CREATE FUNCTION orbit_tenant_internal.read_snapshot(p_subsidiary uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE a record; result jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 IF a.status='legacy' THEN
 SELECT jsonb_build_object('subsidiary_id',a.subsidiary_id,'name',a.name,'persona',a.persona,'executive_role',a.executive_role,'revision',w.revision,'payload',w.payload) INTO result FROM public.orbit_workspace w WHERE w.id='main';
 ELSE
 SELECT jsonb_build_object('subsidiary_id',a.subsidiary_id,'name',a.name,'persona',a.persona,'executive_role',a.executive_role,'revision',w.revision,'payload',w.payload) INTO result FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=a.subsidiary_id AND w.activated_at IS NOT NULL;
 END IF;
 IF result IS NULL THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.read_snapshot(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.read_snapshot(uuid) TO authenticated;
CREATE FUNCTION public.orbit_workspace_snapshot_v1(p_subsidiary uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.read_snapshot(p_subsidiary)$$;
REVOKE ALL ON FUNCTION public.orbit_workspace_snapshot_v1(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_workspace_snapshot_v1(uuid) TO authenticated;
-- Group rollup is constrained to explicitly authorised CEO/COO operational memberships.
-- No detailed business rows or member lists are returned, only per-subsidiary aggregates.
CREATE FUNCTION orbit_tenant_internal.group_overview() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 WITH allowed AS (
 SELECT a.*,CASE WHEN a.status='legacy' THEN (SELECT w.payload FROM public.orbit_workspace w WHERE w.id='main') ELSE (SELECT w.payload FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=a.subsidiary_id AND w.activated_at IS NOT NULL) END AS payload
 FROM orbit_tenant_internal.authorized_workspaces() a WHERE a.executive_role IN ('ceo','coo') AND a.persona='admin'
 ), metrics AS (
 SELECT a.subsidiary_id,a.name,a.executive_role,
 count(x.activity) AS activities,
 count(x.activity) FILTER (WHERE NOT(coalesce(btrim(x.activity->>'status'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(btrim(x.activity->>'stage'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$')) AS open_activities
 FROM allowed a LEFT JOIN LATERAL jsonb_array_elements(a.payload->'activities') AS x(activity) ON true WHERE a.payload IS NOT NULL
 GROUP BY a.subsidiary_id,a.name,a.executive_role
 )
 SELECT jsonb_build_object('group','PipoNex Group','subsidiaries',coalesce(jsonb_agg(to_jsonb(m) ORDER BY m.name),'[]'::jsonb),'total_activities',coalesce(sum(m.activities),0),'open_activities',coalesce(sum(m.open_activities),0)) FROM metrics m
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.group_overview() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_tenant_internal.group_overview() TO authenticated;
CREATE FUNCTION public.foreward_group_overview_v1() RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$SELECT orbit_tenant_internal.group_overview()$$;
REVOKE ALL ON FUNCTION public.foreward_group_overview_v1() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.foreward_group_overview_v1() TO authenticated;
