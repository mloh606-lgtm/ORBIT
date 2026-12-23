-- Activity-edit leases are isolated from workspace JSON and from ordinary activity messages.
CREATE SCHEMA IF NOT EXISTS orbit_edit_internal;
REVOKE ALL ON SCHEMA orbit_edit_internal FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA orbit_edit_internal TO authenticated;
CREATE TABLE IF NOT EXISTS orbit_edit_internal.leases (
 activity_id text PRIMARY KEY,
 holder_uid uuid NOT NULL,
 holder_slot smallint NOT NULL,
 tab_token uuid NOT NULL,
 expires_at timestamptz NOT NULL
);
ALTER TABLE orbit_edit_internal.leases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE orbit_edit_internal.leases FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION orbit_edit_internal.manage_lease(p_activity text,p_token uuid,p_action text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' SET lock_timeout TO '3s'
AS $$
DECLARE uid uuid:=auth.uid(); actor record; a jsonb; rev bigint; l orbit_edit_internal.leases%ROWTYPE; acquired boolean:=false; stamp timestamptz;
BEGIN
 SELECT member_slot,role,display_name INTO actor FROM public.orbit_allowed_emails WHERE email=lower(auth.jwt()->>'email') AND is_active;
 IF uid IS NULL OR actor.member_slot IS NULL THEN RAISE EXCEPTION 'ORBIT_ACCESS_DENIED' USING ERRCODE='42501'; END IF;
 IF p_activity IS NULL OR length(p_activity) NOT BETWEEN 1 AND 200 OR p_token IS NULL OR p_action IS NULL OR p_action NOT IN ('inspect','acquire','renew','release') THEN RAISE EXCEPTION 'Invalid activity lease request'; END IF;
 IF p_action='release' THEN
  DELETE FROM orbit_edit_internal.leases WHERE activity_id=p_activity AND holder_uid=uid AND tab_token=p_token;
  RETURN jsonb_build_object('released',true);
 END IF;
 -- Acquire and record writes serialize on the existing workspace row. Renew/inspect do not take that lock.
 IF p_action='acquire' THEN
  SELECT v, w.revision INTO a,rev FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') v WHERE w.id='main' AND v->>'id'=p_activity FOR SHARE OF w;
 ELSE
  SELECT v, w.revision INTO a,rev FROM public.orbit_workspace w CROSS JOIN LATERAL jsonb_array_elements(w.payload->'activities') v WHERE w.id='main' AND v->>'id'=p_activity;
 END IF;
 IF a IS NULL THEN RETURN jsonb_build_object('missing',true,'acquired',false,'locked',false); END IF;
 IF p_action IN ('acquire','renew') THEN
  IF actor.role='observer' OR NOT ('m'||actor.member_slot IN (a->>'createdBy',a->>'ownerId',a->>'coLeadId')) THEN
   RAISE EXCEPTION 'ORBIT_ACTIVITY_EDIT_DENIED' USING ERRCODE='42501';
  END IF;
  IF p_action='acquire' THEN
   INSERT INTO orbit_edit_internal.leases(activity_id,holder_uid,holder_slot,tab_token,expires_at)
    VALUES(p_activity,uid,actor.member_slot,p_token,clock_timestamp()+interval '90 seconds')
    ON CONFLICT(activity_id) DO UPDATE SET holder_uid=EXCLUDED.holder_uid,holder_slot=EXCLUDED.holder_slot,tab_token=EXCLUDED.tab_token,expires_at=EXCLUDED.expires_at
    WHERE orbit_edit_internal.leases.expires_at<=clock_timestamp() OR (orbit_edit_internal.leases.holder_uid=uid AND orbit_edit_internal.leases.tab_token=p_token)
    RETURNING * INTO l;
   acquired:=FOUND;
  ELSE
   UPDATE orbit_edit_internal.leases SET expires_at=clock_timestamp()+interval '90 seconds'
    WHERE activity_id=p_activity AND holder_uid=uid AND tab_token=p_token AND expires_at>clock_timestamp() RETURNING * INTO l;
   acquired:=FOUND;
  END IF;
 END IF;
 IF NOT acquired THEN SELECT * INTO l FROM orbit_edit_internal.leases WHERE activity_id=p_activity AND expires_at>clock_timestamp(); END IF;
 IF l.activity_id IS NOT NULL AND l.expires_at>clock_timestamp() THEN
  RETURN jsonb_build_object('locked',true,'acquired',acquired OR (p_action='inspect' AND l.holder_uid=uid AND l.tab_token=p_token),
   'editor',coalesce((SELECT display_name FROM public.orbit_allowed_emails WHERE member_slot=l.holder_slot AND is_active LIMIT 1),'Another team member'),
   'expires_at',l.expires_at,'lease_seconds',greatest(0,floor(extract(epoch FROM (l.expires_at-clock_timestamp())))),
   'revision',rev,'activity',a);
 END IF;
 RETURN jsonb_build_object('locked',false,'acquired',false,'revision',rev,'activity',a);
END;
$$;
REVOKE ALL ON FUNCTION orbit_edit_internal.manage_lease(text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION orbit_edit_internal.manage_lease(text,uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.orbit_activity_edit_lease(p_activity text,p_token uuid,p_action text)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path TO ''
AS $$ SELECT orbit_edit_internal.manage_lease(p_activity,p_token,p_action) $$;
REVOKE ALL ON FUNCTION public.orbit_activity_edit_lease(text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_activity_edit_lease(text,uuid,text) TO authenticated;

-- Planning sequence, Nudges and completion acknowledgements are independent communications;
-- changes to the activity itself (including deletion/completion/reopening/checklist) are protected.
CREATE OR REPLACE FUNCTION orbit_edit_internal.protected_fields(a jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $$
 SELECT CASE WHEN a IS NULL THEN NULL ELSE
 (a - ARRAY['planOrder','planDate','planHistory','nudges','completion','completionHistory'])
 || CASE WHEN jsonb_typeof(a->'completion')='object' THEN jsonb_build_object('completion',(a->'completion')-ARRAY['ackBy','seen']) ELSE '{}'::jsonb END
 || CASE WHEN jsonb_typeof(a->'completionHistory')='array' THEN jsonb_build_object('completionHistory',coalesce((SELECT jsonb_agg(e-ARRAY['ackBy','seen'] ORDER BY ord) FROM jsonb_array_elements(a->'completionHistory') WITH ORDINALITY x(e,ord)),'[]'::jsonb)) ELSE '{}'::jsonb END
 END
$$;
REVOKE ALL ON FUNCTION orbit_edit_internal.protected_fields(jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION orbit_edit_internal.guard_workspace_edit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE uid uuid:=auth.uid(); tok text:=current_setting('orbit.activity_edit_token',true); expected text:=nullif(current_setting('orbit.activity_edit_activity',true),''); conflict_name text;
BEGIN
 IF uid IS NULL OR new.id<>'main' OR new.payload->'activities' IS NOT DISTINCT FROM old.payload->'activities' THEN RETURN new; END IF;
 IF expected IS NOT NULL AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(old.payload->'activities') o
  LEFT JOIN LATERAL (SELECT v FROM jsonb_array_elements(new.payload->'activities') v WHERE v->>'id'=expected) n ON true
  WHERE o->>'id'=expected AND orbit_edit_internal.protected_fields(o) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.v)
 ) AND NOT EXISTS(
  SELECT 1 FROM orbit_edit_internal.leases WHERE activity_id=expected AND holder_uid=uid AND tab_token::text=tok AND expires_at>clock_timestamp()
 ) THEN RAISE EXCEPTION 'ORBIT_EDIT_LEASE_EXPIRED: Reopen the activity before saving' USING ERRCODE='P0001'; END IF;
 SELECT coalesce((SELECT display_name FROM public.orbit_allowed_emails WHERE member_slot=l.holder_slot AND is_active LIMIT 1),'Another team member')
 INTO conflict_name
 FROM orbit_edit_internal.leases l
 LEFT JOIN LATERAL (SELECT v FROM jsonb_array_elements(old.payload->'activities') v WHERE v->>'id'=l.activity_id) o ON true
 LEFT JOIN LATERAL (SELECT v FROM jsonb_array_elements(new.payload->'activities') v WHERE v->>'id'=l.activity_id) n ON true
 WHERE l.expires_at>clock_timestamp() AND NOT (l.holder_uid=uid AND l.tab_token::text=coalesce(tok,''))
 AND orbit_edit_internal.protected_fields(o.v) IS DISTINCT FROM orbit_edit_internal.protected_fields(n.v)
 LIMIT 1;
 IF FOUND THEN RAISE EXCEPTION 'ORBIT_ACTIVITY_LOCKED: % is editing this activity',conflict_name USING ERRCODE='P0001'; END IF;
 RETURN new;
END;
$$;
REVOKE ALL ON FUNCTION orbit_edit_internal.guard_workspace_edit() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS orbit_activity_edit_guard ON public.orbit_workspace;
CREATE TRIGGER orbit_activity_edit_guard BEFORE UPDATE OF payload ON public.orbit_workspace FOR EACH ROW EXECUTE FUNCTION orbit_edit_internal.guard_workspace_edit();

-- Preserve the original compare-and-swap RPC and all existing triggers/permissions.
CREATE OR REPLACE FUNCTION public.orbit_write_workspace_locked(p_expected_revision bigint,p_payload jsonb,p_edit_activity text,p_edit_token uuid)
RETURNS bigint LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' SET lock_timeout TO '5s'
AS $$
BEGIN
 IF auth.uid() IS NULL OR p_edit_activity IS NULL OR p_edit_token IS NULL THEN RAISE EXCEPTION 'Invalid edit session' USING ERRCODE='42501'; END IF;
 PERFORM set_config('orbit.activity_edit_activity',p_edit_activity,true);
 PERFORM set_config('orbit.activity_edit_token',p_edit_token::text,true);
 RETURN public.orbit_write_workspace(p_expected_revision,p_payload);
END;
$$;
REVOKE ALL ON FUNCTION public.orbit_write_workspace_locked(bigint,jsonb,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.orbit_write_workspace_locked(bigint,jsonb,text,uuid) TO authenticated;

