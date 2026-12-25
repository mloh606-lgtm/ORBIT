CREATE TABLE IF NOT EXISTS orbit_tenant_internal.historical_completion_evidence(subsidiary_id uuid NOT NULL,activity_id text NOT NULL,creator_people_id uuid NOT NULL,source_revision bigint NOT NULL,source_kind text NOT NULL,evidence jsonb NOT NULL,PRIMARY KEY(subsidiary_id,activity_id));
ALTER TABLE orbit_tenant_internal.historical_completion_evidence ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.historical_completion_evidence FROM PUBLIC,anon,authenticated;
INSERT INTO orbit_tenant_internal.historical_completion_evidence
SELECT r.subsidiary_id,r.record_id,i.people_id,h.revision,h.source_kind,jsonb_build_object('id',x->>'id','status',x->'status','stage',x->'stage','createdBy',x->'createdBy')
FROM orbit_tenant_internal.operational_records r JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=r.subsidiary_id AND 'm'||m.member_slot=r.body->>'createdBy' JOIN orbit_tenant_internal.identities i USING(email)
JOIN orbit_tenant_internal.unified_recovery_history h ON h.source_kind='legacy' AND h.workspace_key='main' AND h.subsidiary_id IS NULL AND h.revision=332 AND h.protected
CROSS JOIN LATERAL jsonb_array_elements(h.payload->'activities') x
WHERE r.collection='activities' AND orbit_tenant_internal.has_historical_completion(r.subsidiary_id,r.body) AND x->>'id'=r.record_id AND x->'createdBy' IS NOT DISTINCT FROM r.body->'createdBy' AND (x->>'status'='Done' OR x->>'stage'='Done') AND coalesce(x->'completion'->>'id','')='' ON CONFLICT (subsidiary_id,activity_id) DO NOTHING;
DO $t$ BEGIN IF (SELECT count(*) FROM orbit_tenant_internal.historical_completion_evidence)<>42 THEN RAISE EXCEPTION 'Evidence count mismatch'; END IF; END $t$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.has_historical_completion(p_subsidiary uuid,p_activity jsonb) RETURNS boolean LANGUAGE sql STABLE SET search_path TO '' AS $f$
SELECT coalesce(p_activity->'completion'->>'id','')='' AND (coalesce(p_activity->>'status'='Done',false) OR coalesce(p_activity->>'stage'='Done',false)) AND EXISTS(SELECT 1 FROM orbit_tenant_internal.historical_completion_evidence e JOIN orbit_tenant_internal.memberships m ON m.subsidiary_id=e.subsidiary_id AND 'm'||m.member_slot=p_activity->>'createdBy' JOIN orbit_tenant_internal.identities i ON i.email=m.email AND i.people_id=e.creator_people_id WHERE e.subsidiary_id=p_subsidiary AND e.activity_id=p_activity->>'id')
$f$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.has_historical_completion(uuid,jsonb) FROM PUBLIC,anon,authenticated;
