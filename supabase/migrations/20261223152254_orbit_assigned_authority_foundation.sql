-- Assigned Authority foundation. NOT a runtime cutover.
-- Current grants are copied once; re-reconcile under locks at cutover.
CREATE TABLE orbit_tenant_internal.assigned_authority (
  subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.subsidiaries(id) ON DELETE CASCADE,
  email text NOT NULL CHECK (email=lower(btrim(email))),
  auth_user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  authority text NOT NULL CHECK (authority IN ('foreward','executive_nudge','nudge_override','intray_submit')),
  assigned_at timestamptz NOT NULL DEFAULT now(),
  assigned_by text NOT NULL,
  PRIMARY KEY(subsidiary_id,email,authority)
);
ALTER TABLE orbit_tenant_internal.assigned_authority ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.assigned_authority FROM PUBLIC, anon, authenticated;
CREATE INDEX assigned_authority_auth_user_idx ON orbit_tenant_internal.assigned_authority(auth_user_id);
-- Unverified legacy identities retain planned grants but cannot exercise them.
WITH eligible AS (
 SELECT s.id AS subsidiary_id,a.email,u.id AS auth_user_id,a.executive_role
 FROM orbit_tenant_internal.subsidiaries s CROSS JOIN public.orbit_allowed_emails a
 LEFT JOIN auth.users u ON lower(u.email)=a.email AND u.email_confirmed_at IS NOT NULL
 WHERE s.status='legacy' AND a.is_active AND a.role='admin' AND a.executive_role IN ('ceo','coo')
 UNION ALL
 SELECT s.id,m.email,u.id,m.executive_role
 FROM orbit_tenant_internal.subsidiaries s
 JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=s.id
 JOIN orbit_tenant_internal.identities i ON i.email=m.email
 LEFT JOIN auth.users u ON u.id=i.auth_user_id AND lower(u.email)=m.email AND u.email_confirmed_at IS NOT NULL
 WHERE s.status='active' AND m.active AND m.persona='admin' AND m.executive_role IN ('ceo','coo')
 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=s.id AND w.activated_at IS NOT NULL)
)
INSERT INTO orbit_tenant_internal.assigned_authority(subsidiary_id,email,auth_user_id,authority,assigned_by)
SELECT e.subsidiary_id,e.email,e.auth_user_id,p.authority,'migration:legacy_authority'
FROM eligible e CROSS JOIN (VALUES ('foreward'),('executive_nudge'),('nudge_override'),('intray_submit')) p(authority)
WHERE p.authority<>'nudge_override' OR e.executive_role='ceo';
CREATE FUNCTION orbit_tenant_internal.has_assigned_authority(p_subsidiary uuid,p_authority text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT auth.uid() IS NOT NULL AND EXISTS (
 SELECT 1 FROM orbit_tenant_internal.assigned_authority g
 JOIN orbit_tenant_internal.authorized_workspaces() a ON a.subsidiary_id=g.subsidiary_id
 JOIN auth.users u ON u.id=g.auth_user_id AND lower(u.email)=g.email AND u.email_confirmed_at IS NOT NULL
 WHERE g.subsidiary_id=p_subsidiary AND g.authority=p_authority
 AND g.auth_user_id=auth.uid() AND g.email=lower(auth.jwt()->>'email')
 AND a.status IN ('legacy','active') AND a.persona='admin'
 );
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.has_assigned_authority(uuid,text) FROM PUBLIC,anon,authenticated;
-- No existing endpoints, privileges, user roles, or activation state changed.
