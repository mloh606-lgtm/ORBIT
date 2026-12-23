-- Read-only reconciliation gate. No production mutations.
-- Exact provenance or deterministic legacy activity ID only; never match by title alone.
SELECT t.id,t.status,t.assigned_slot,t.organised_at,
       coalesce(m.matches,0) AS linked_count,m.activity_id,
       CASE WHEN coalesce(m.matches,0)>1 THEN 'REVIEW_MULTIPLE'
            WHEN m.matches=1 THEN 'PRESERVE_LINK'
            WHEN t.status='Organised' THEN 'PRESERVE_HISTORICAL_UNLINKED'
            ELSE 'PRESERVE_PENDING' END AS migration_disposition
FROM public.orbit_intray t
LEFT JOIN LATERAL (
 SELECT count(*) AS matches,min(a->>'id') AS activity_id
 FROM public.orbit_workspace w
 CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') a
 WHERE a->>'sourceIntrayId'=t.id::text OR a->>'id'='tray_'||t.id::text
) m ON true
ORDER BY t.created_at,t.id;
-- Historical unlinked rows must remain non-routable; do not invent activity IDs.
-- Linked pending rows require migration as organised only after destination provenance validation.
-- Preserve original status and metadata in migration audit.
