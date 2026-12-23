-- Hybrid operational record storage: one shared relation, subsidiary scope, ordered records.
-- Compatibility writes still run through original guarded workspace/snapshot tables.
-- Both mirrors and their source row commit or roll back together.
SET LOCAL lock_timeout='3s';
LOCK TABLE public.orbit_workspace, orbit_tenant_internal.workspace_snapshots IN SHARE ROW EXCLUSIVE MODE;
CREATE TABLE orbit_tenant_internal.record_sets(
 subsidiary_id uuid PRIMARY KEY REFERENCES orbit_tenant_internal.subsidiaries(id),
 revision bigint NOT NULL,
 scalar_payload jsonb NOT NULL CHECK(jsonb_typeof(scalar_payload)='object'),
 array_keys text[] NOT NULL
);
CREATE TABLE orbit_tenant_internal.operational_records(
 subsidiary_id uuid NOT NULL REFERENCES orbit_tenant_internal.record_sets(subsidiary_id) ON DELETE CASCADE,
 collection text NOT NULL CHECK(length(collection)>0),
 ordinal bigint NOT NULL CHECK(ordinal>0),
 record_id text,
 body jsonb NOT NULL,
 PRIMARY KEY(subsidiary_id,collection,ordinal)
);
CREATE INDEX orbit_operational_record_lookup ON orbit_tenant_internal.operational_records(subsidiary_id,collection,record_id) WHERE record_id IS NOT NULL;
ALTER TABLE orbit_tenant_internal.record_sets ENABLE ROW LEVEL SECURITY;
ALTER TABLE orbit_tenant_internal.operational_records ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON orbit_tenant_internal.record_sets,orbit_tenant_internal.operational_records FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.sync_operational_records(p_subsidiary uuid,p_revision bigint,p_payload jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE arrays text[]; scalars jsonb;
BEGIN
 IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object' OR p_subsidiary IS NULL OR p_revision IS NULL THEN RAISE EXCEPTION 'Invalid operational record set';END IF;
 SELECT coalesce(array_agg(e.key ORDER BY e.key) FILTER(WHERE jsonb_typeof(e.value)='array'),ARRAY[]::text[]),coalesce(jsonb_object_agg(e.key,e.value) FILTER(WHERE jsonb_typeof(e.value)<>'array'),'{}'::jsonb)
 INTO arrays,scalars FROM jsonb_each(p_payload) e;
 INSERT INTO orbit_tenant_internal.record_sets(subsidiary_id,revision,scalar_payload,array_keys) VALUES(p_subsidiary,p_revision,scalars,arrays)
 ON CONFLICT(subsidiary_id) DO UPDATE SET revision=EXCLUDED.revision,scalar_payload=EXCLUDED.scalar_payload,array_keys=EXCLUDED.array_keys;
 INSERT INTO orbit_tenant_internal.operational_records(subsidiary_id,collection,ordinal,record_id,body)
 SELECT p_subsidiary,e.key,x.ord,CASE WHEN jsonb_typeof(x.item)='object' THEN x.item->>'id' END,x.item
 FROM jsonb_each(p_payload) e CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(e.value)='array' THEN e.value ELSE '[]'::jsonb END) WITH ORDINALITY x(item,ord)
 ON CONFLICT(subsidiary_id,collection,ordinal) DO UPDATE SET record_id=EXCLUDED.record_id,body=EXCLUDED.body
 WHERE operational_records.body IS DISTINCT FROM EXCLUDED.body OR operational_records.record_id IS DISTINCT FROM EXCLUDED.record_id;
 DELETE FROM orbit_tenant_internal.operational_records r WHERE r.subsidiary_id=p_subsidiary AND
 (NOT(r.collection=ANY(arrays)) OR r.ordinal>jsonb_array_length(CASE WHEN jsonb_typeof(p_payload->r.collection)='array' THEN p_payload->r.collection ELSE '[]'::jsonb END));
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.sync_operational_records(uuid,bigint,jsonb) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.assemble_operational_payload(p_subsidiary uuid) RETURNS jsonb
LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT s.scalar_payload || coalesce((SELECT jsonb_object_agg(k.key,coalesce((SELECT jsonb_agg(r.body ORDER BY r.ordinal) FROM orbit_tenant_internal.operational_records r WHERE r.subsidiary_id=s.subsidiary_id AND r.collection=k.key),'[]'::jsonb)) FROM unnest(s.array_keys) AS k(key)),'{}'::jsonb)
 FROM orbit_tenant_internal.record_sets s WHERE s.subsidiary_id=p_subsidiary
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.assemble_operational_payload(uuid) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION orbit_tenant_internal.capture_legacy_records() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE sid uuid; actual record;
BEGIN
 IF NEW.id='main' THEN
 SELECT id INTO STRICT sid FROM orbit_tenant_internal.subsidiaries WHERE status='legacy';
 SELECT w.revision,w.payload INTO STRICT actual FROM public.orbit_workspace w WHERE w.id='main';
 PERFORM orbit_tenant_internal.sync_operational_records(sid,actual.revision,actual.payload);
 END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.capture_legacy_records() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_hybrid_records_sync AFTER INSERT OR UPDATE OF payload,revision ON public.orbit_workspace FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.capture_legacy_records();
CREATE FUNCTION orbit_tenant_internal.capture_subsidiary_records() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM orbit_tenant_internal.sync_operational_records(NEW.subsidiary_id,NEW.revision,NEW.payload);
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.capture_subsidiary_records() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER orbit_hybrid_records_sync AFTER INSERT OR UPDATE OF payload,revision ON orbit_tenant_internal.workspace_snapshots FOR EACH ROW EXECUTE FUNCTION orbit_tenant_internal.capture_subsidiary_records();
-- Backfill within same locked transaction; no original data rewritten.
DO $backfill$
DECLARE r record;
BEGIN
 FOR r IN SELECT s.id sid,w.revision,w.payload FROM orbit_tenant_internal.subsidiaries s JOIN public.orbit_workspace w ON w.id='main' WHERE s.status='legacy'
 UNION ALL SELECT w.subsidiary_id,w.revision,w.payload FROM orbit_tenant_internal.workspace_snapshots w LOOP
 PERFORM orbit_tenant_internal.sync_operational_records(r.sid,r.revision,r.payload);
 IF orbit_tenant_internal.assemble_operational_payload(r.sid) IS DISTINCT FROM r.payload THEN RAISE EXCEPTION 'Hybrid backfill parity failed';END IF;
 END LOOP;
END $backfill$;
-- Fail closed if a mirror is missing, stale or its source has been removed.
CREATE VIEW orbit_tenant_internal.current_record_sets WITH (security_invoker=true) AS
 SELECT r.* FROM orbit_tenant_internal.record_sets r JOIN orbit_tenant_internal.subsidiaries s ON s.id=r.subsidiary_id JOIN public.orbit_workspace w ON w.id='main' AND w.revision=r.revision WHERE s.status='legacy'
 UNION ALL SELECT r.* FROM orbit_tenant_internal.record_sets r JOIN orbit_tenant_internal.workspace_snapshots w ON w.subsidiary_id=r.subsidiary_id AND w.revision=r.revision AND w.activated_at IS NOT NULL JOIN orbit_tenant_internal.subsidiaries s ON s.id=r.subsidiary_id WHERE s.status='active';
REVOKE ALL ON orbit_tenant_internal.current_record_sets FROM PUBLIC,anon,authenticated;
-- Retain existing permission gate and API contract; reconstruct from tagged rows.
CREATE OR REPLACE FUNCTION orbit_tenant_internal.read_snapshot(p_subsidiary uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE a record; result jsonb;
BEGIN
 SELECT * INTO a FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 SELECT jsonb_build_object('subsidiary_id',a.subsidiary_id,'name',a.name,'persona',a.persona,'executive_role',a.executive_role,'revision',r.revision,'payload',orbit_tenant_internal.assemble_operational_payload(a.subsidiary_id)) INTO result FROM orbit_tenant_internal.current_record_sets r WHERE r.subsidiary_id=a.subsidiary_id;
 IF result IS NULL OR result->'payload'='null'::jsonb THEN RAISE EXCEPTION 'ORBIT_SUBSIDIARY_ACCESS_DENIED' USING ERRCODE='42501';END IF;
 RETURN result;
END $$;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.group_overview() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 WITH metrics AS (
 SELECT a.subsidiary_id,a.name,a.executive_role,count(r.body) AS activities,
 count(r.body) FILTER(WHERE NOT(coalesce(btrim(r.body->>'status'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(btrim(r.body->>'stage'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$')) AS open_activities
 FROM orbit_tenant_internal.authorized_workspaces() a JOIN orbit_tenant_internal.current_record_sets s ON s.subsidiary_id=a.subsidiary_id
 LEFT JOIN orbit_tenant_internal.operational_records r ON r.subsidiary_id=a.subsidiary_id AND r.collection='activities'
 WHERE a.executive_role IN ('ceo','coo') AND a.persona='admin'
 GROUP BY a.subsidiary_id,a.name,a.executive_role
 )
 SELECT jsonb_build_object('group','PipoNex Group','subsidiaries',coalesce(jsonb_agg(to_jsonb(m) ORDER BY m.name),'[]'::jsonb),'total_activities',coalesce(sum(m.activities),0),'open_activities',coalesce(sum(m.open_activities),0)) FROM metrics m
$$;
