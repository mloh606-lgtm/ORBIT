CREATE OR REPLACE VIEW orbit_tenant_internal.unified_cookie_ledger AS SELECT u.*, (SELECT i.people_id FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=u.subsidiary_id AND 'm'||m.member_slot=u.member_id) AS member_people_id FROM (SELECT subsidiary_id,
    source_path,
    id,
    recorded_at,
    member_id,
    activity_id,
    title,
    event,
    delta_quarters,
    reason,
    actor,
    period_marker
   FROM orbit_tenant_internal.cookie_ledger l) u;
CREATE OR REPLACE VIEW orbit_tenant_internal.unified_cookie_state AS SELECT u.*, (SELECT i.people_id FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) WHERE m.subsidiary_id=u.subsidiary_id AND 'm'||m.member_slot=u.member_id) AS member_people_id FROM (SELECT subsidiary_id,
    source_path,
    activity_id,
    member_id,
    title,
    quarters,
    status,
    reasons
   FROM orbit_tenant_internal.cookie_state c) u;