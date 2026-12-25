ALTER TABLE orbit_tenant_internal.unified_edit_leases ALTER COLUMN holder_slot DROP NOT NULL;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.bind_lease_people_identity() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $f$
BEGIN
SELECT i.people_id INTO STRICT NEW.holder_people_id FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=NEW.holder_uid AND (NEW.subsidiary_id IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=NEW.subsidiary_id AND m.email=i.email AND m.active AND m.persona<>'observer'));
IF NEW.holder_people_id IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
RETURN NEW;
END $f$;

CREATE OR REPLACE FUNCTION orbit_tenant_internal.mutate_edit_lease(p_subsidiary uuid,p_activity text,p_uid uuid,p_slot smallint,p_token uuid,p_action text)
RETURNS SETOF orbit_tenant_internal.unified_edit_leases LANGUAGE plpgsql SET search_path TO '' AS $f$
DECLARE k text:=coalesce(p_subsidiary::text,'legacy'); pid uuid;
BEGIN
SELECT i.people_id INTO STRICT pid FROM orbit_tenant_internal.identities i WHERE i.auth_user_id=p_uid AND (p_subsidiary IS NULL OR EXISTS(SELECT 1 FROM orbit_tenant_internal.memberships m WHERE m.subsidiary_id=p_subsidiary AND m.email=i.email AND m.active AND m.persona<>'observer'));
IF pid IS NULL THEN RAISE EXCEPTION 'Unbound lease identity' USING ERRCODE='42501'; END IF;
IF p_action='acquire' THEN
RETURN QUERY INSERT INTO orbit_tenant_internal.unified_edit_leases AS l(scope_key,subsidiary_id,activity_id,holder_uid,holder_slot,tab_token,expires_at,holder_people_id)
VALUES(k,p_subsidiary,p_activity,p_uid,p_slot,p_token,clock_timestamp()+interval '90 seconds',pid)
ON CONFLICT(scope_key,activity_id) DO UPDATE SET holder_uid=excluded.holder_uid,holder_slot=excluded.holder_slot,holder_people_id=excluded.holder_people_id,tab_token=excluded.tab_token,expires_at=excluded.expires_at
WHERE l.expires_at<=clock_timestamp() OR (l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid) RETURNING l.*;
ELSIF p_action='renew' THEN
RETURN QUERY UPDATE orbit_tenant_internal.unified_edit_leases l SET expires_at=clock_timestamp()+interval '90 seconds' WHERE l.scope_key=k AND l.activity_id=p_activity AND l.holder_uid=p_uid AND l.tab_token=p_token AND l.holder_people_id=pid AND l.expires_at>clock_timestamp() RETURNING l.*;
ELSE RAISE EXCEPTION 'Invalid internal lease mutation'; END IF;
END $f$;