CREATE OR REPLACE FUNCTION orbit_edit_internal.guard_workspace_edit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE uid uuid:=auth.uid(); tok text:=current_setting('orbit.activity_edit_token',true); expected text:=nullif(current_setting('orbit.activity_edit_activity',true),''); conflict_name text;
BEGIN
 IF uid IS NULL OR new.id<>'main' OR new.payload->'activities' IS NOT DISTINCT FROM old.payload->'activities' THEN RETURN new; END IF;
 IF expected IS NOT NULL AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(old.payload->'activities') AS o(activity)
  LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(new.payload->'activities') AS x(activity) WHERE x.activity->>'id'=expected) n ON true
  WHERE o.activity->>'id'=expected AND orbit_edit_internal.protected_fields(o.activity) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.activity)
 ) AND NOT EXISTS(
  SELECT 1 FROM orbit_edit_internal.leases WHERE activity_id=expected AND holder_uid=uid AND tab_token::text=tok AND expires_at>clock_timestamp()
 ) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_EXPIRED: Reopen the activity before saving' USING ERRCODE='P0001'; END IF;
 SELECT coalesce((SELECT display_name FROM public.orbit_allowed_emails WHERE member_slot=l.holder_slot AND is_active LIMIT 1),'Another team member')
 INTO conflict_name
 FROM orbit_edit_internal.leases l
 LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(old.payload->'activities') AS x(activity) WHERE x.activity->>'id'=l.activity_id) o ON true
 LEFT JOIN LATERAL (SELECT x.activity FROM jsonb_array_elements(new.payload->'activities') AS x(activity) WHERE x.activity->>'id'=l.activity_id) n ON true
 WHERE l.expires_at>clock_timestamp() AND NOT (l.holder_uid=uid AND l.tab_token::text=coalesce(tok,''))
 AND orbit_edit_internal.protected_fields(o.activity) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.activity)
 LIMIT 1;
 IF FOUND THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: % is editing this activity',conflict_name USING ERRCODE='P0001'; END IF;
 RETURN new;
END;
$$;

