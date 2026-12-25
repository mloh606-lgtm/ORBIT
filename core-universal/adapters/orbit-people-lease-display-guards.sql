CREATE OR REPLACE FUNCTION orbit_edit_internal.guard_workspace_edit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid:=auth.uid(); tok text:=current_setting('orbit.activity_edit_token',true); expected text:=nullif(current_setting('orbit.activity_edit_activity',true),''); conflict_name text;
BEGIN
 IF uid IS NULL OR new.id<>'main' OR new.payload->'activities' IS NOT DISTINCT FROM old.payload->'activities' THEN RETURN new; END IF;
 IF expected IS NOT NULL AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(old.payload->'activities') AS o(activity)
  LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(new.payload->'activities') AS x(activity) WHERE x.activity->>'id'=expected) n ON true
  WHERE o.activity->>'id'=expected AND orbit_edit_internal.protected_fields(o.activity) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.activity)
 ) AND NOT EXISTS(
  SELECT 1 FROM orbit_edit_internal.lease_read WHERE activity_id=expected AND holder_uid=uid AND tab_token::text=tok AND expires_at>clock_timestamp()
 ) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_EXPIRED: Reopen the activity before saving' USING ERRCODE='P0001'; END IF;
 SELECT coalesce((SELECT i.display_name FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id WHERE s.name='NexPipo' AND m.active AND i.auth_user_id=l.holder_uid LIMIT 1),'Another team member')
 INTO conflict_name
 FROM orbit_edit_internal.lease_read l
 LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(old.payload->'activities') AS x(activity) WHERE x.activity->>'id'=l.activity_id) o ON true
 LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(new.payload->'activities') AS x(activity) WHERE x.activity->>'id'=l.activity_id) n ON true
 WHERE l.expires_at>clock_timestamp() AND NOT (l.holder_uid=uid AND l.tab_token::text=coalesce(tok,''))
 AND orbit_edit_internal.protected_fields(o.activity) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.activity)
 LIMIT 1;
 IF FOUND THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: % is editing this activity',conflict_name USING ERRCODE='P0001'; END IF;
 RETURN new;
END;
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.shared_ui_lease(p_subsidiary uuid, p_activity text, p_token uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE c jsonb; r jsonb; l record;
BEGIN
 IF EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() x WHERE x.subsidiary_id=p_subsidiary AND x.status='legacy') THEN
  r:=orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,p_token,p_action);
  IF p_action='release' THEN RETURN jsonb_build_object('released',true); END IF;
  RETURN r;
 END IF;
 IF p_action='inspect' THEN
   c:=orbit_tenant_internal.shared_ui_context(p_subsidiary);
   IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(c->'payload'->'activities') x WHERE x->>'id'=p_activity) THEN RETURN jsonb_build_object('missing',true,'revision',c->'revision'); END IF;
   SELECT x.expires_at,x.holder_people_id,x.holder_uid INTO l FROM orbit_tenant_internal.activity_lease_read x WHERE x.subsidiary_id=p_subsidiary AND x.activity_id=p_activity AND x.expires_at>clock_timestamp();
   RETURN jsonb_build_object('locked',FOUND,'revision',c->'revision','editor',coalesce((SELECT i.display_name FROM orbit_tenant_internal.identities i JOIN orbit_tenant_internal.memberships m USING(email) WHERE m.subsidiary_id=p_subsidiary AND m.active AND i.people_id=l.holder_people_id AND i.auth_user_id=l.holder_uid),'Another team member'));
 END IF;
 r:=orbit_tenant_internal.activity_lease(p_subsidiary,p_activity,p_token,p_action);
 RETURN r||jsonb_build_object('lease_seconds',90);
END $function$
;