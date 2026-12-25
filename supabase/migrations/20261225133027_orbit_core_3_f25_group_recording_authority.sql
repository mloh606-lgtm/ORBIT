CREATE FUNCTION orbit_tenant_internal.group_settings_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM auth.users u JOIN orbit_tenant_internal.identities i ON i.auth_user_id=u.id AND i.email=lower(u.email) JOIN orbit_tenant_internal.super_admins sa ON sa.email=i.email JOIN orbit_tenant_internal.memberships m ON m.email=i.email AND m.active AND m.persona='admin' JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id AND s.status='legacy' AND s.name='NexPipo' WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND i.email=lower(auth.jwt()->>'email'))
 AND (SELECT count(*) FROM orbit_tenant_internal.super_admins sa JOIN orbit_tenant_internal.memberships m ON m.email=sa.email AND m.active AND m.persona='admin' JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id AND s.status='legacy' AND s.name='NexPipo')=2
$$;
REVOKE ALL ON FUNCTION orbit_tenant_internal.group_settings_admin() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.organisation_settings_admin(p_subsidiary uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM auth.users u WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL AND lower(u.email)=lower(auth.jwt()->>'email'))
 AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=p_subsidiary AND ((s.status='legacy' AND s.name='NexPipo') OR (s.status='active' AND EXISTS(SELECT 1 FROM orbit_tenant_internal.workspace_snapshots w WHERE w.subsidiary_id=s.id AND w.activated_at IS NOT NULL))))
 AND (EXISTS(SELECT 1 FROM orbit_tenant_internal.authorized_workspaces() w WHERE w.subsidiary_id=p_subsidiary AND w.persona='admin') OR orbit_tenant_internal.group_settings_admin())
$$;
CREATE OR REPLACE FUNCTION public.orbit_recording_history(p_before bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if NOT orbit_tenant_internal.group_settings_admin() then raise exception 'Verified Group Super Admin required' USING ERRCODE='42501'; end if;
 return (select coalesce(jsonb_agg(to_jsonb(e) order by e.id desc),'[]'::jsonb) from (select * from orbit_private.security_events where p_before is null or id<p_before order by id desc limit greatest(1,least(coalesce(p_limit,100),200))) e);
end $function$
;
CREATE OR REPLACE FUNCTION public.orbit_recording_prune(p_confirm text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n bigint;
begin
 if NOT orbit_tenant_internal.group_settings_admin() then raise exception 'Verified Group Super Admin required' USING ERRCODE='42501'; end if;
 perform pg_advisory_xact_lock(591905);
 if p_confirm is null then select count(*) into n from orbit_private.security_events e join orbit_private.security_recording_settings s on split_part(e.event_type,'.',1)=s.category where e.occurred_at<now()-make_interval(days=>s.retention_days);
 elsif p_confirm='DELETE EXPIRED' then delete from orbit_private.security_events e using orbit_private.security_recording_settings s where split_part(e.event_type,'.',1)=s.category and e.occurred_at<now()-make_interval(days=>s.retention_days); get diagnostics n=row_count;
 else raise exception 'Invalid confirmation'; end if;
 if p_confirm='DELETE EXPIRED' then perform orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'group_recording_prune',jsonb_build_object('scope','group','removed',n)); end if;
 return n;
end $function$
;
CREATE OR REPLACE FUNCTION public.orbit_recording_settings(p_category text DEFAULT NULL::text, p_enabled boolean DEFAULT NULL::boolean, p_days integer DEFAULT NULL::integer, p_reset boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if NOT orbit_tenant_internal.group_settings_admin() then raise exception 'Verified Group Super Admin required' USING ERRCODE='42501'; end if;
 if p_reset is true or p_category is not null then perform pg_advisory_xact_lock(591905); end if;
 if p_reset is true then
 update orbit_private.security_recording_settings set enabled=category not in ('calendar_detail','activity','debug'),retention_days=case category when 'account' then 90 when 'harvest' then 90 when 'calendar_detail' then 7 when 'recovery' then 30 when 'debug' then 3 else 14 end;
 elsif p_category is not null then
 if p_enabled is null or p_days is null or p_days not between 1 and 365 then raise exception 'Invalid recording settings'; end if;
 update orbit_private.security_recording_settings set enabled=p_enabled,retention_days=p_days where category=p_category;
 if not found then raise exception 'Unknown recording category'; end if;
 end if;
 if p_reset is true or p_category is not null then perform orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'group_recording_settings',jsonb_build_object('scope','group','reset',p_reset,'category',p_category,'enabled',p_enabled,'retention_days',p_days)); end if;
 return (select jsonb_agg(to_jsonb(s) order by category) from orbit_private.security_recording_settings s);
end $function$
;
CREATE OR REPLACE FUNCTION public.orbit_recording_storage()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb;
begin
 if NOT orbit_tenant_internal.group_settings_admin() then raise exception 'Verified Group Super Admin required' USING ERRCODE='42501'; end if;
 select jsonb_build_object('records',count(*),'logical_bytes',coalesce(sum(pg_column_size(e)),0),'allocated_bytes',pg_total_relation_size('orbit_private.security_events'::regclass),'budget_bytes',5242880,'warning_bytes',4194304) into result from orbit_private.security_events e;
 return result;
end $function$
;