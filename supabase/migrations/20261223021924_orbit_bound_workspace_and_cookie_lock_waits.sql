-- Bound lock waits without changing transaction semantics, grants or data.
ALTER FUNCTION public.orbit_write_workspace(bigint,jsonb) SET lock_timeout TO '5s';
ALTER FUNCTION public.orbit_cookie_refresh() SET lock_timeout TO '3s';
