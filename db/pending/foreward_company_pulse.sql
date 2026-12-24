-- Add scoped Pulse metrics to existing authorised group snapshot.
BEGIN;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.group_overview()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 WITH authorised AS (
 SELECT a.subsidiary_id,a.name,a.executive_role,a.status
 FROM orbit_tenant_internal.authorized_workspaces() a JOIN orbit_tenant_internal.current_record_sets s ON s.subsidiary_id=a.subsidiary_id
 WHERE a.executive_role IN ('ceo','coo') AND a.persona='admin'
 ), activity_rows AS (
 SELECT a.subsidiary_id,r.record_id,r.body,
 NOT(coalesce(btrim(r.body->>'status'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(btrim(r.body->>'stage'),'') ~* '^(done|completed?|closed|cancelled|canceled|archived)$') AS is_open,
 coalesce(r.body->>'blocked','false')='true' AS blocked,
 coalesce(r.body->>'date','')<>'' AND r.body->>'date'<to_char(now() AT TIME ZONE 'Asia/Kuala_Lumpur','YYYY-MM-DD') AS overdue,
 coalesce(r.body->>'priority','')~* 'high|critical|urgent' AS priority,
 EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests t WHERE t.subsidiary_id=a.subsidiary_id AND t.attention_activity_id=r.record_id AND t.attention_recipient=auth.uid() AND t.attention_resolved_at IS NULL) AS flagged
 FROM authorised a JOIN orbit_tenant_internal.operational_records r ON r.subsidiary_id=a.subsidiary_id AND r.collection='activities'
 ), metrics AS (
 SELECT a.subsidiary_id,a.name,a.executive_role,a.status,
 count(r.record_id) AS activities,count(r.record_id) FILTER(WHERE r.is_open) AS open_activities,
 count(r.record_id) FILTER(WHERE r.is_open AND (r.blocked OR r.overdue OR r.priority OR r.flagged)) AS attention_activities,
 count(r.record_id) FILTER(WHERE r.is_open AND r.blocked) AS blocked_activities,
 count(r.record_id) FILTER(WHERE r.is_open AND r.overdue) AS overdue_activities,
 (SELECT count(*) FROM orbit_tenant_internal.operational_records c WHERE c.subsidiary_id=a.subsidiary_id AND c.collection='customers') AS customers,
 (SELECT count(*) FROM orbit_tenant_internal.intray_requests t WHERE t.subsidiary_id=a.subsidiary_id AND t.attention_activity_id IS NULL AND t.status='In-tray') AS awaiting_organisation
 FROM authorised a LEFT JOIN activity_rows r ON r.subsidiary_id=a.subsidiary_id GROUP BY a.subsidiary_id,a.name,a.executive_role,a.status
 )
 SELECT jsonb_build_object('group','PipoNex Group','subsidiaries',coalesce(jsonb_agg(to_jsonb(m) ORDER BY m.name),'[]'::jsonb),'total_activities',coalesce(sum(m.activities),0),'open_activities',coalesce(sum(m.open_activities),0)) FROM metrics m
$function$;
COMMIT;
