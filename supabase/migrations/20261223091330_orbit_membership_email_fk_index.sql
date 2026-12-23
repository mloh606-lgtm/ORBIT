-- Cover the identity foreign key and email-first membership lookups; no data or grants changed.
SET LOCAL lock_timeout = '5s';
CREATE INDEX IF NOT EXISTS orbit_memberships_email_idx ON orbit_tenant_internal.memberships(email);
