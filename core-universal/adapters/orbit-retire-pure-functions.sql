CREATE OR REPLACE FUNCTION orbit_tenant_internal.activity_nudge_response(p_activity jsonb, p_actor text, p_event text, p_choice text, p_now timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE e jsonb; idx bigint; result jsonb:=p_activity; day date; 
BEGIN
 IF p_choice IS NULL OR p_choice NOT IN ('accept','later','dismiss') OR p_now IS NULL OR p_actor IS NULL THEN RAISE EXCEPTION 'Invalid response' USING ERRCODE='22023'; END IF;
 SELECT x,ord INTO STRICT e,idx FROM jsonb_array_elements(coalesce(p_activity->'nudges','[]')) WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_event;
 IF e->>'to' IS DISTINCT FROM p_actor OR coalesce(e->>'seen','false')='true' OR orbit_core.nudge_effective_release(e) IS NULL OR orbit_core.nudge_effective_release(e)>p_now OR coalesce((e->>'snoozeUntil')::timestamptz>p_now,false) THEN RAISE EXCEPTION 'Nudge response denied' USING ERRCODE='42501'; END IF;
 IF p_choice='later' THEN e:=e||jsonb_build_object('snoozeUntil',p_now+interval '2 hours');
 ELSE
 e:=e||jsonb_build_object('seen',true,'seenAt',p_now,'response',p_choice); e:=e||jsonb_build_object('ackAt',p_now);
 IF p_choice='accept' THEN
 IF NOT orbit_tenant_internal.nudge_recipient_eligible(p_activity,p_actor) OR coalesce(p_activity->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_activity->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity no longer eligible' USING ERRCODE='42501'; END IF;
 day:=least((p_now AT TIME ZONE 'Asia/Kuala_Lumpur')::date,(p_activity->>'date')::date,(p_activity->'planDate'->>p_actor)::date);
 result:=result||jsonb_build_object('planDate',coalesce(result->'planDate','{}')||jsonb_build_object(p_actor,day));
 e:=e||jsonb_build_object('progressAtAcceptance',coalesce((p_activity->>'progress')::numeric,0));
 END IF; END IF;
 RETURN jsonb_set(result,ARRAY['nudges',(idx-1)::text],e,false);
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.build_activity_nudge(p_activity jsonb, p_actor text, p_recipient text, p_kind text, p_reason text, p_accountability boolean, p_day date, p_now timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE k text; reason text; release_at timestamptz;
BEGIN
 IF NOT orbit_tenant_internal.nudge_recipient_eligible(p_activity,p_recipient) OR p_actor IS NULL OR p_actor !~ '^m[1-9][0-9]*$' THEN RAISE EXCEPTION 'Invalid Nudge participant' USING ERRCODE='42501'; END IF;
 IF coalesce(p_activity->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_activity->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity closed' USING ERRCODE='42501'; END IF;
 k:=orbit_core.nudge_kind(p_kind);
 release_at:=orbit_tenant_internal.nudge_release_at(p_day,(p_activity->>'date')::date,p_now);
 IF orbit_tenant_internal.nudge_standard_blocked(p_activity->'nudges',p_recipient,p_now) THEN RAISE EXCEPTION 'A Nudge is pending or sent in the last 24 hours'; END IF;
 reason:=left(btrim(coalesce(nullif(p_reason,''),CASE k WHEN 'Focus' THEN 'This work may deserve earlier attention.' WHEN 'Unblock' THEN 'Review whether a blocker or dependency can be resolved.' WHEN 'Momentum' THEN 'Consider the next small step towards completion.' WHEN 'Anticipate' THEN 'Consider preparing for the upcoming deadline.' WHEN 'Reconnect' THEN 'Consider whether a customer follow-up is useful.' WHEN 'Assist' THEN 'Consider whether a colleague needs help.' WHEN 'Decide' THEN 'Consider whether a decision is needed to move this work forward.' ELSE 'Consider whether this activity still belongs in your current plan.' END)),280);
 RETURN jsonb_build_object('id',gen_random_uuid(),'to',p_recipient,'from',p_actor,'at',p_now,'availableAt',release_at,'seen',false,'kind',k,'accountability',coalesce(p_accountability,false),'reason',reason);
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.build_executive_nudge(p_activity jsonb, p_actor text, p_kind text, p_message text, p_mode text, p_source text, p_now timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE recipient text; pending boolean; recent boolean;
BEGIN
IF p_kind IS NULL OR p_kind NOT IN ('Update','Verify','Focus') OR p_mode IS NULL OR p_mode NOT IN ('standard','custom','ceo_override','nudge_override') OR (p_mode<>'standard' AND p_kind<>'Focus') OR length(btrim(coalesce(p_message,''))) NOT BETWEEN 1 AND 2000 OR p_source IS NULL OR p_source NOT IN ('FOREWARD','ORBIT') OR p_now IS NULL OR p_actor IS NULL OR p_actor !~ '^m[1-9][0-9]*$' THEN RAISE EXCEPTION 'Invalid executive Nudge' USING ERRCODE='22023'; END IF;
IF coalesce(p_activity->>'status','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' OR coalesce(p_activity->>'stage','')~* '^(done|completed?|closed|cancelled|canceled|archived)$' THEN RAISE EXCEPTION 'Activity closed' USING ERRCODE='42501'; END IF;
recipient:=coalesce(nullif(p_activity->>'ownerId',''),p_activity->>'createdBy');
IF NOT orbit_tenant_internal.nudge_recipient_eligible(p_activity,recipient) THEN RAISE EXCEPTION 'No accountable recipient' USING ERRCODE='42501'; END IF;
SELECT coalesce(bool_or(coalesce(x->>'seen','false')<>'true'),false),coalesce(bool_or(orbit_core.nudge_effective_release(x)>p_now-interval '24 hours'),false) INTO pending,recent FROM jsonb_array_elements(coalesce(p_activity->'nudges','[]')) x WHERE x->>'to'=recipient;
IF p_mode='standard' AND (pending OR recent) THEN RAISE EXCEPTION 'A Nudge is pending or was sent within 24 hours'; END IF;
RETURN jsonb_build_object('event',jsonb_build_object('id',gen_random_uuid(),'to',recipient,'from',p_actor,'at',p_now,'availableAt',p_now,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source',p_source,'sendMode',p_mode),'pending',pending,'recent',recent);
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.capture_scoped_history()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE policy record;
BEGIN
IF OLD.activated_at IS NOT NULL AND NEW.revision>OLD.revision AND EXISTS(SELECT 1 FROM orbit_tenant_internal.subsidiaries s WHERE s.id=OLD.subsidiary_id AND s.status='active') THEN
INSERT INTO orbit_tenant_internal.recovery_policies(subsidiary_id) VALUES(OLD.subsidiary_id) ON CONFLICT DO NOTHING;
SELECT enabled,max_revisions,max_days INTO STRICT policy FROM orbit_tenant_internal.recovery_policies WHERE subsidiary_id=OLD.subsidiary_id;
IF orbit_core.should_capture_history(OLD.payload,NEW.payload,policy.enabled) THEN
INSERT INTO orbit_tenant_internal.unified_recovery_history(source_kind,workspace_key,subsidiary_id,revision,payload) VALUES('scoped',OLD.subsidiary_id::text,OLD.subsidiary_id,OLD.revision,OLD.payload) ON CONFLICT DO NOTHING;
PERFORM orbit_tenant_internal.prune_recovery_history('scoped',OLD.subsidiary_id::text,policy.max_revisions,policy.max_days);
END IF;
END IF;
RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.nudge_standard_blocked(p_events jsonb, p_recipient text, p_now timestamp with time zone)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$ SELECT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(p_events,'[]')) e WHERE e->>'to'=p_recipient AND (coalesce(e->>'seen','false')<>'true' OR orbit_core.nudge_effective_release(e)>p_now-interval '24 hours')) $function$
;
CREATE OR REPLACE FUNCTION public.orbit_recovery_manage(p_action text DEFAULT 'list'::text, p_count integer DEFAULT NULL::integer, p_days integer DEFAULT NULL::integer, p_revision bigint DEFAULT NULL::bigint, p_expected bigint DEFAULT NULL::bigint, p_confirm text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; target jsonb; n bigint; result jsonb; cutoff bigint;
begin
 IF NOT EXISTS (SELECT 1 FROM orbit_tenant_internal.universal_activity_actor((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE name='NexPipo' AND status='legacy')) a WHERE a.persona='admin') THEN RAISE EXCEPTION 'ORBIT_ADMIN_REQUIRED' USING ERRCODE='42501'; END IF;
 if p_action='settings' then
 if p_count is null or p_days is null or p_count not in (10,25,50,100) or p_days not in (7,30,90) then raise exception 'Invalid retention limits'; end if;
 update orbit_private.recovery_settings set max_revisions=p_count,max_days=p_days,updated_at=now(),updated_by=auth.uid() where id=true;
 PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.settings','main',jsonb_build_object('max_revisions',p_count,'max_days',p_days));
 elsif p_action='export' then
 PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.export','main');
 return jsonb_build_object('format','ORBIT recovery history v1','exported_at',now(),'snapshots',coalesce((select jsonb_agg(jsonb_set(to_jsonb(h),'{payload}',h.payload-'privateDocuments') order by revision desc) from orbit_private.recovery_history_read h where workspace_id='main'),'[]'::jsonb));
 elsif p_action in ('prune','clear') then
 if p_confirm is distinct from 'DELETE HISTORY' then raise exception 'Confirmation required'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected then raise exception 'Workspace changed; refresh and export again'; end if;
 if p_action='prune' then n=orbit_private.prune_history(); else delete from orbit_tenant_internal.unified_recovery_history where source_kind='legacy' and workspace_key='main' and not protected; get diagnostics n=row_count; end if;
 PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.'||p_action,'main',jsonb_build_object('deleted',n,'revision',p_expected));
 return jsonb_build_object('deleted',n);
 elsif p_action='checkpoint' then
 if NOT orbit_tenant_internal.recovery_confirmation_matches(p_confirm,'PROTECT CURRENT') then raise exception 'Confirmation required'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected then raise exception 'Workspace changed; refresh before protecting'; end if;
 if not exists(select 1 from orbit_private.recovery_history_read where workspace_id='main' and revision=w.revision and protected) and (select count(*) from orbit_private.recovery_history_read where workspace_id='main' and protected)>=3 then raise exception 'Protected checkpoint limit reached'; end if;
 PERFORM orbit_tenant_internal.protect_history_checkpoint('legacy',w.id,w.revision,w.payload,w.updated_by);
 PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.checkpoint','main',jsonb_build_object('revision',w.revision));
 return jsonb_build_object('protected_revision',w.revision);
 elsif p_action in ('restore','preview') then
 if p_action='restore' and (NOT orbit_tenant_internal.recovery_confirmation_matches(p_confirm,'RESTORE '||p_revision::text) or p_revision is null) then raise exception 'Confirmation required'; end if;
 select * into w from public.orbit_workspace where id='main' for update;
 if not found or w.revision is distinct from p_expected then raise exception 'Workspace changed; refresh before restoring'; end if;
 select payload into target from orbit_private.recovery_history_read where workspace_id='main' and revision=p_revision;
 if not found then raise exception 'Snapshot unavailable'; end if;
 if jsonb_typeof(target) is distinct from 'object' or jsonb_typeof(target->'activities') is distinct from 'array' or jsonb_typeof(target->'members') is distinct from 'array' or jsonb_typeof(target->'customers') is distinct from 'array' or jsonb_typeof(target->'notes') is distinct from 'array' then raise exception 'Invalid recovery payload'; end if;
 perform orbit_private.validate_workspace_payload(target);
 -- Restore operational collections only; existing member identities remain durable.
 target:=jsonb_set(target,'{members}',w.payload->'members'); target:=jsonb_set(target,'{privateDocuments}',coalesce(w.payload->'privateDocuments','[]'::jsonb)); PERFORM orbit_tenant_internal.validate_recovery_collections(target); PERFORM orbit_core.validate_recovery_activity_history(w.payload,target); PERFORM orbit_tenant_internal.validate_recovery_document_links(w.payload,target); PERFORM orbit_tenant_internal.validate_recovery_intray_links((SELECT id FROM orbit_tenant_internal.subsidiaries WHERE name='NexPipo' AND status='legacy'),w.payload,target); IF p_action='restore' AND EXISTS(SELECT 1 FROM orbit_edit_internal.lease_read l WHERE l.expires_at>clock_timestamp()) THEN RAISE EXCEPTION 'Close active editing leases before restoring'; END IF;
 if exists(select 1 from public.orbit_intray t where t.status='Organised' and exists(select 1 from jsonb_array_elements(w.payload->'activities') a where orbit_tenant_internal.intray_compat_link_matches(a,t.id)) and not exists(select 1 from jsonb_array_elements(target->'activities') a where orbit_tenant_internal.intray_compat_link_matches(a,t.id))) then raise exception 'Restore would break organised In-tray links; reconciliation required'; end if;
 if exists(select 1 from public.orbit_workpack_links l where exists(select 1 from jsonb_array_elements(w.payload->'activities') a where a->>'id'=l.activity_id) and not exists(select 1 from jsonb_array_elements(target->'activities') a where a->>'id'=l.activity_id)) then raise exception 'Restore would break document links; reconciliation required'; end if;
 if p_action='preview' then
 return jsonb_build_object('current_revision',w.revision,'target_revision',p_revision,'activities_before',jsonb_array_length(w.payload->'activities'),'activities_after',jsonb_array_length(target->'activities'),'customers_before',jsonb_array_length(w.payload->'customers'),'customers_after',jsonb_array_length(target->'customers'),'notes_before',jsonb_array_length(w.payload->'notes'),'notes_after',jsonb_array_length(target->'notes'),'link_checks_passed',true);
 end if;
 IF NOT EXISTS(SELECT 1 FROM orbit_private.recovery_history_read WHERE workspace_id='main' AND revision=w.revision AND protected) AND (SELECT count(*) FROM orbit_private.recovery_history_read WHERE workspace_id='main' AND protected)>=3 THEN RAISE EXCEPTION 'Protected checkpoint limit reached; export before reviewing retention'; END IF;
 PERFORM orbit_tenant_internal.protect_history_checkpoint('legacy',w.id,w.revision,w.payload,w.updated_by);
 n=public.orbit_write_workspace(w.revision,target);
 PERFORM 1 WHERE orbit_tenant_internal.record_security_event(auth.uid(),'recovery.restore','main',jsonb_build_object('restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision));
 PERFORM orbit_tenant_internal.record_subsidiary_audit(lower(auth.jwt()->>'email'),'recovery_restore',jsonb_build_object('subsidiary_id',(SELECT id FROM orbit_tenant_internal.subsidiaries WHERE name='NexPipo' AND status='legacy'),'restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision));
 return jsonb_build_object('restored_revision',p_revision,'new_revision',n,'safety_revision',w.revision);
 elsif p_action<>'list' then raise exception 'Unknown recovery action';
 end if;
 select jsonb_build_object('max_revisions',s.max_revisions,'max_days',s.max_days,'current_revision',(select revision from public.orbit_workspace where id='main'),'snapshots',coalesce((select jsonb_agg(jsonb_build_object('revision',h.revision,'saved_at',h.saved_at,'protected',h.protected,'activities',jsonb_array_length(h.payload->'activities'),'customers',jsonb_array_length(h.payload->'customers')) order by h.revision desc) from orbit_private.recovery_history_read h where h.workspace_id='main'),'[]'::jsonb)) into result from orbit_private.recovery_settings s where id=true;
 return result;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.orbit_unified_nudge_tracking_v1()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
with scope as (select distinct w.subsidiary_id from orbit_tenant_internal.authorized_workspaces() w where auth.uid() is not null and w.persona='admin' and orbit_tenant_internal.has_assigned_authority(w.subsidiary_id,'foreward') and orbit_tenant_internal.has_assigned_authority(w.subsidiary_id,'executive_nudge')),
events as (select r.subsidiary_id,r.record_id activity_id,r.body->>'title' title,n->>'id' nudge_id,n->>'source' source,n->>'kind' kind,n->>'response' response,orbit_core.nudge_effective_release(n) released_at,coalesce(n->>'seen','false')='true' seen,n->>'seenAt' seen_at,n->>'ackAt' ack_at,(n->>'snoozeUntil')::timestamptz snooze_until from orbit_tenant_internal.operational_records r join scope s using(subsidiary_id) cross join lateral jsonb_array_elements(coalesce(r.body->'nudges','[]')) n where r.collection='activities'),
classified as (select *,case when seen then 'Acknowledged' when released_at is null then 'Unknown' when released_at>statement_timestamp() then 'Scheduled' when snooze_until>statement_timestamp() then 'Snoozed' when released_at<=statement_timestamp()-interval '24 hours' then 'Review escalation' else 'Awaiting acknowledgement' end state from events)
select coalesce(jsonb_agg(to_jsonb(c) order by released_at desc nulls last,nudge_id),'[]'::jsonb) from classified c;
$function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.simple_nudge_acknowledgement(p_activity jsonb, p_actor text, p_event text, p_now timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$ DECLARE e jsonb; pos bigint; BEGIN SELECT x,ord INTO STRICT e,pos FROM jsonb_array_elements(coalesce(p_activity->'nudges','[]')) WITH ORDINALITY t(x,ord) WHERE x->>'id'=p_event; IF p_actor IS NULL OR p_actor !~ '^m[1-9][0-9]*$' OR e->>'to' IS DISTINCT FROM p_actor OR e->>'seen'='true' OR p_now IS NULL OR orbit_core.nudge_effective_release(e) IS NULL OR orbit_core.nudge_effective_release(e)>p_now OR coalesce((e->>'snoozeUntil')::timestamptz,'-infinity'::timestamptz)>p_now THEN RAISE EXCEPTION 'ORBIT_NUDGE_ACK_DENIED' USING ERRCODE='42501'; END IF; e:=e||jsonb_build_object('seen',true,'seenAt',p_now); e:=e||jsonb_build_object('ackAt',p_now); RETURN jsonb_set(p_activity,ARRAY['nudges',(pos-1)::text],e,false); END $function$
;
CREATE OR REPLACE FUNCTION orbit_private.snapshot_workspace()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
IF orbit_core.should_capture_history(old.payload,new.payload,coalesce((SELECT p.enabled FROM orbit_tenant_internal.recovery_policies p JOIN orbit_tenant_internal.subsidiaries s ON s.id=p.subsidiary_id WHERE s.name='NexPipo' AND s.status='legacy'),true)) THEN
INSERT INTO orbit_tenant_internal.unified_recovery_history(source_kind,workspace_key,revision,payload,actor) VALUES('legacy',old.id,old.revision,old.payload,old.updated_by) ON CONFLICT DO NOTHING;
PERFORM orbit_private.prune_history();
END IF;
RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.validate_ranked_choreography_move(p_activities jsonb, p_persona text, p_actor text, p_person text, p_day date, p_activity text, p_after text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
DECLARE before_ids text[]; natural_ids text[]; a jsonb; 
BEGIN
 IF p_day IS NULL OR p_activity IS NULL THEN RAISE EXCEPTION 'Invalid movement' USING ERRCODE='22023'; END IF;
 before_ids:=orbit_tenant_internal.choreography_ranked_queue(p_activities,p_person,p_day,false);
 IF NOT orbit_core.valid_choreography_move(before_ids,p_after,p_activity) THEN RAISE EXCEPTION 'Invalid single activity movement' USING ERRCODE='22023'; END IF;
 SELECT x INTO STRICT a FROM jsonb_array_elements(p_activities) x WHERE x->>'id'=p_activity;
 IF NOT orbit_tenant_internal.can_choreograph_activity(p_persona,p_actor,p_person,a) THEN RAISE EXCEPTION 'Choreography authority denied' USING ERRCODE='42501'; END IF;
 natural_ids:=orbit_tenant_internal.choreography_ranked_queue(p_activities,p_person,p_day,true);
 RETURN jsonb_build_object('fromRank',array_position(before_ids,p_activity)-1,'rank',array_position(p_after,p_activity)-1,'naturalRank',array_position(natural_ids,p_activity)-1,'changed',array_position(p_after,p_activity)<>array_position(natural_ids,p_activity));
END $function$
;
DROP FUNCTION orbit_tenant_internal.should_capture_history(jsonb,jsonb,boolean),orbit_tenant_internal.valid_choreography_move(text[],text[],text),orbit_tenant_internal.nudge_kind(text),orbit_tenant_internal.nudge_effective_release(jsonb),orbit_tenant_internal.validate_recovery_activity_history(jsonb,jsonb);
