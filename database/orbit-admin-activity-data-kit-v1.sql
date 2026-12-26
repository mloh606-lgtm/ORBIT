-- ORBIT Data Management Kit: activities; existing workspace writer and audit.
create or replace function orbit_tenant_internal.admin_activity_batch(
 p_subsidiary uuid,p_mode text,p_revision bigint,p_operation text,p_rows jsonb,p_request uuid,p_confirmation text
) returns jsonb language plpgsql security definer set search_path to '' set lock_timeout to '5s' as $fn$
declare actor record; w record; st text; candidate jsonb; items jsonb; row_data jsonb; old_item jsonb; item jsonb; row_id text; pos bigint; mid text; owner_slot text; k text; v text; stage_value text; results jsonb:='[]'; affected jsonb:='[]'; seen_ids text[]:='{}'; success_count int:=0; rejected_count int:=0; skipped_count int:=0; n bigint; sig text; saved jsonb; v_source_kind text; v_workspace_key text; idx int:=0; roster jsonb; snapshot jsonb; result jsonb; lock_count int;
begin
 if auth.uid() is null or not orbit_tenant_internal.is_group_super_admin() then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 -- Lock verified membership and group authority; never accept an actor from the client.
 select * into strict actor from orbit_tenant_internal.universal_activity_actor(p_subsidiary);
 if actor.persona<>'admin' then raise exception 'Active subsidiary administrator membership required' using errcode='42501'; end if;
 perform 1 from orbit_tenant_internal.super_admins s where s.email=actor.email for share;
 if not found or not orbit_tenant_internal.is_group_super_admin() then raise exception 'Group Super Admin required' using errcode='42501'; end if;
 if p_mode not in ('list','export','preview','execute','release_checkpoint') or p_mode is null then raise exception 'Invalid mode'; end if;
 select status into strict st from orbit_tenant_internal.subsidiaries where id=p_subsidiary;
 mid:='m'||actor.member_slot;
 v_source_kind:=case when st='legacy' then 'legacy' else 'scoped' end;
 v_workspace_key:=case when st='legacy' then 'main' else p_subsidiary::text end;
 if p_mode='release_checkpoint' then
   if p_revision is null or p_confirmation is distinct from 'RELEASE PROTECTION' or jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows)<>1 or jsonb_typeof(p_rows->0) is distinct from 'number' then raise exception 'Explicit checkpoint selection and confirmation required'; end if;
   n:=(p_rows->>0)::bigint;
   select * into strict w from orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
   if w.revision is distinct from p_revision or n>=w.revision then raise exception 'Refresh; only older checkpoints may be released'; end if;
   if not exists(select 1 from orbit_tenant_internal.audit a where a.action='recovery_export' and a.actor_auth_uid=auth.uid() and a.attributed_subsidiary_id=p_subsidiary and a.details->>'revision'=n::text) then raise exception 'Export this checkpoint before releasing protection'; end if;
   update orbit_tenant_internal.unified_recovery_history h set protected=false where h.source_kind=v_source_kind and h.workspace_key=v_workspace_key and h.revision=n and h.protected;
   if not found then raise exception 'Protected checkpoint not found'; end if;
   perform orbit_tenant_internal.record_subsidiary_audit(actor.email,'admin_checkpoint_release',jsonb_build_object('subsidiary_id',p_subsidiary,'released_revision',n,'revision',w.revision));
   return jsonb_build_object('subsidiary_id',p_subsidiary,'released_revision',n,'revision',w.revision);
 end if;
 if p_mode in ('list','export') then
   snapshot:=orbit_tenant_internal.read_snapshot(p_subsidiary);
   select coalesce(jsonb_agg(orbit_core_adapter.activity_deep_identity(p_subsidiary,a) order by ord),'[]') into items from jsonb_array_elements(snapshot->'payload'->'activities') with ordinality t(a,ord);
   select coalesce(jsonb_agg(jsonb_build_object('id',i.people_id,'name',i.display_name) order by i.display_name),'[]') into roster from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary and m.active and m.persona<>'observer' and i.auth_user_id is not null and m.member_slot is not null;
   if p_mode='export' then
     if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows)=0 or p_revision is distinct from (snapshot->>'revision')::bigint then raise exception 'Select records and refresh the current revision'; end if;
     select coalesce(jsonb_agg(a),'[]') into items from jsonb_array_elements(items) a where p_rows ? (a->>'id');
     if jsonb_array_length(items)<>jsonb_array_length(p_rows) then raise exception 'Invalid or duplicate export record ID'; end if;
     perform orbit_tenant_internal.record_subsidiary_audit(actor.email,'admin_activity_export',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',p_revision,'ids',p_rows));
   end if;
   return jsonb_build_object('subsidiary_id',p_subsidiary,'revision',snapshot->'revision','activities',items,'roster',roster,'actor_id',orbit_core_adapter.people_id(p_subsidiary,mid),'checkpoints',(select coalesce(jsonb_agg(jsonb_build_object('revision',h.revision,'saved_at',h.saved_at) order by h.revision desc),'[]') from orbit_tenant_internal.unified_recovery_history h where h.source_kind=v_source_kind and h.workspace_key=v_workspace_key and h.protected),'projects',coalesce(snapshot->'payload'->'projects','[]'),'customers',(select coalesce(jsonb_agg(jsonb_build_object('id',c->>'id','name',c->>'name')),'[]') from jsonb_array_elements(snapshot->'payload'->'customers') c));
 end if;
 if p_operation is null or p_operation not in ('import','update','delete','cancel') or p_request is null or p_revision is null or jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 100 or pg_column_size(p_rows)>750000 then raise exception 'Invalid batch: 1–100 rows and a current revision required'; end if;
 sig:=md5(jsonb_build_array(p_subsidiary,p_revision,p_operation,p_rows,p_request,auth.uid())::text);
 if p_mode='execute' and p_confirmation is distinct from sig then raise exception 'Preview and confirmation required'; end if;
 select * into strict w from orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 if p_mode='execute' then
   select a.details into saved from orbit_tenant_internal.audit a where a.action='admin_activity_batch' and a.attributed_subsidiary_id=p_subsidiary and a.details->>'request_id'=p_request::text limit 1;
   if found then
     if saved->>'signature' is distinct from sig then raise exception 'Request ID already used'; end if;
     return saved->'result'||jsonb_build_object('replayed',true);
   end if;
 end if;
 if w.revision is distinct from p_revision then raise exception 'Workspace changed; reload and preview again' using errcode='40001'; end if;
 candidate:=w.payload;
 v_source_kind:=case when st='legacy' then 'legacy' else 'scoped' end;
 v_workspace_key:=case when st='legacy' then 'main' else p_subsidiary::text end;
 for row_data in select value from jsonb_array_elements(p_rows) loop
   idx:=idx+1; row_id:=row_data->>'id';
   begin
     if jsonb_typeof(row_data) is distinct from 'object' or row_id is null or row_id!~'^[A-Za-z0-9_-]{1,200}$' then raise exception 'Valid permanent record ID required'; end if;
     if row_id=any(seen_ids) then raise exception 'Duplicate record ID in file'; end if;
     seen_ids:=array_append(seen_ids,row_id);
     if p_operation in ('delete','cancel') and row_data-'id'<>'{}' then raise exception 'Only record ID allowed for this operation'; end if;
     if p_operation in ('import','update') and row_data-array['id','title','notes','date','startDate','time','type','priority','location','ownerId','projectId','customerId','stage']<>'{}' then raise exception 'Unknown or protected field'; end if;
     select t.a,t.i into old_item,pos from jsonb_array_elements(candidate->'activities') with ordinality t(a,i) where t.a->>'id'=row_id;
     if p_operation='import' and old_item is not null then
       skipped_count:=skipped_count+1; results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','skipped','message','Record ID already exists')); continue;
     elsif p_operation<>'import' and old_item is null then raise exception 'Record does not exist in this subsidiary'; end if;
     if old_item is not null and (exists(select 1 from orbit_tenant_internal.activity_lease_read l where l.subsidiary_id=p_subsidiary and l.activity_id=row_id and l.expires_at>clock_timestamp()) or (st='legacy' and exists(select 1 from orbit_edit_internal.lease_read l where l.activity_id=row_id and l.expires_at>clock_timestamp()))) then raise exception 'Active editing session; close it before bulk administration'; end if;
     if p_operation='delete' then
       if coalesce(old_item->>'status','')~*'^(done|completed?|closed|cancelled|canceled|archived)$' or coalesce(old_item->>'stage','')~*'^(done|completed?|closed|cancelled|canceled|archived)$' or coalesce(old_item->>'sourceIntrayId','')<>'' or exists(select 1 from unnest(array['completion','completionHistory','reopenHistory','checklistHistory','planHistory','planDate','planOrder','nudges','activityUpdates','checklist']) f where old_item?f and old_item->f not in ('[]','{}','null')) then raise exception 'Protected history or closed activity; cancel instead where permitted'; end if;
       if exists(select 1 from orbit_activity_internal.events e where e.subsidiary_id=p_subsidiary and e.activity_id=row_id and (e.message_subject is not null or e.reply_to_event_id is not null or e.kind ilike '%message%')) or exists(select 1 from orbit_tenant_internal.historical_completion_evidence e where e.subsidiary_id=p_subsidiary and e.activity_id=row_id) or exists(select 1 from public.orbit_direction_commitments e where e.legacy_subsidiary_id=p_subsidiary and e.activity_id=row_id) or exists(select 1 from public.orbit_direction_outcomes e where e.legacy_subsidiary_id=p_subsidiary and e.activity_id=row_id) then raise exception 'Activity has protected communication or commitment history'; end if;
       if exists(select 1 from jsonb_array_elements(candidate->'activities') a where a->>'dependsOn'=row_id) then raise exception 'Another activity depends on this record'; end if;
       if st='legacy' and (exists(select 1 from public.orbit_workpack_links l where l.activity_id=row_id) or exists(select 1 from public.orbit_intray t where t.status='Organised' and orbit_tenant_internal.intray_compat_link_matches(old_item,t.id))) then raise exception 'Linked activity cannot be deleted'; end if;
       item:=null;
     else
       if old_item is not null and (coalesce(old_item->>'status','')~*'^(done|completed?|closed|cancelled|canceled|archived)$' or coalesce(old_item->>'stage','')~*'^(done|completed?|closed|cancelled|canceled|archived)$') then raise exception 'Closed activity cannot be modified'; end if;
       if p_operation='cancel' then
         if coalesce(old_item->>'sourceIntrayId','')<>'' then raise exception 'Use In-tray lifecycle for linked activity'; end if;
         item:=old_item||jsonb_build_object('stage','Cancelled','status','Cancelled');
       else
         item:=coalesce(old_item,jsonb_build_object('id',row_id,'title','','createdBy',mid,'ownerId',mid,'assignedBy',mid,'createdAt',now(),'coLeadId','','type','To-do','stage','To do','status','Planned','progress',0,'priority','Normal','date',(now() at time zone 'Asia/Kuala_Lumpur')::date,'notes','','time','','location','','customerId','','projectId','','checklist','[]'::jsonb,'storyPoints',0,'blocked',false,'sprintId','','dependsOn',''));
         for k,v in select key,value#>>'{}' from jsonb_each(row_data-'id') loop
           if jsonb_typeof(row_data->k) is distinct from 'string' then raise exception 'Field % must be text',k; end if;
           if k='title' then v:=btrim(v); if length(v) not between 1 and 250 then raise exception 'Title must contain 1–250 characters'; end if;
           elsif k='notes' and length(v)>4000 then raise exception 'Notes exceed 4000 characters';
           elsif k='location' and length(v)>500 then raise exception 'Location exceeds 500 characters';
           elsif k in ('date','startDate') then if v!~'^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Use YYYY-MM-DD for %',k; end if; perform v::date;
           elsif k='time' and v<>'' and v!~'^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'Use HH:MM';
           elsif k='type' and v not in ('To-do','Meeting','Call','Follow-up','Deadline') then raise exception 'Invalid activity type';
           elsif k='priority' and v not in ('Low','Normal','High','Critical') then raise exception 'Invalid priority';
           elsif k='stage' and v not in ('To do','Backlog','In progress','Review','Done') then raise exception 'Invalid stage';
           elsif k='ownerId' then
             if v!~*'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then raise exception 'Owner must be a permanent People ID'; end if;
             select 'm'||m.member_slot into owner_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary and m.people_id=v::uuid and m.active and m.persona<>'observer' and i.auth_user_id is not null and m.member_slot is not null for share of m,i;
             if not found then raise exception 'Owner is not an active member of this subsidiary'; end if;
             if item->>'ownerId' is distinct from owner_slot then item:=item||jsonb_build_object('assignedBy',mid); end if; v:=owner_slot;
           elsif k='customerId' and v<>'' and not exists(select 1 from jsonb_array_elements(candidate->'customers') c where c->>'id'=v) then raise exception 'Unknown customer';
           elsif k='projectId' and v<>'' and not exists(select 1 from jsonb_array_elements(coalesce(candidate->'projects','[]')) p where p->>'id'=v and p->>'status' is distinct from 'Archived') then raise exception 'Unknown or archived project';
           end if;
           if k<>'stage' then item:=item||jsonb_build_object(k,v); end if;
         end loop;
         if length(btrim(coalesce(item->>'title',''))) not between 1 and 250 then raise exception 'Title required'; end if;
         if p_operation='import' and not row_data?'date' then raise exception 'Due date required'; end if;
         if (p_operation='import' and not row_data?'startDate') or (row_data?'date' and not row_data?'startDate' and coalesce(item->>'startDate',item->>'date')>item->>'date') then item:=item||jsonb_build_object('startDate',item->>'date'); end if;
         if coalesce(item->>'startDate',item->>'date')>item->>'date' then raise exception 'Start date must not follow due date'; end if;
         if not exists(select 1 from jsonb_array_elements(candidate->'members') m where m->>'id'=item->>'ownerId') then raise exception 'Owner reference missing'; end if;
         if p_operation='import' and exists(select 1 from jsonb_array_elements(candidate->'activities') a where lower(btrim(a->>'title'))=lower(btrim(item->>'title')) and a->>'date'=item->>'date' and a->>'ownerId'=item->>'ownerId') then skipped_count:=skipped_count+1;results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','skipped','message','Same title, due date and owner already exist'));continue; end if;
         if row_data?'stage' then
           stage_value:=row_data->>'stage';
           if stage_value='Done' then
             if item->>'ownerId' is distinct from mid then raise exception 'Only the accountable owner can complete an activity'; end if;
             item:=orbit_core_adapter.activity_deep_legacy_identity(p_subsidiary,orbit_core.complete_activity(orbit_core_adapter.activity_deep_identity(p_subsidiary,item),orbit_core_adapter.people_id(p_subsidiary,mid),null,clock_timestamp(),gen_random_uuid()));
           else item:=item||jsonb_build_object('stage',stage_value,'status',case when stage_value in ('In progress','Review') then 'In progress' else 'Planned' end,'progress',case stage_value when 'In progress' then 50 when 'Review' then 90 else 0 end); end if;
         end if;
       end if;
     end if;
     if old_item is not null and item is not null then
       perform orbit_tenant_internal.validate_completion_actor(old_item,item,mid);
       perform orbit_tenant_internal.validate_completion_ack(old_item,item,mid);
       perform orbit_tenant_internal.validate_completion_history_prefix(old_item,item);
     end if;
     if item is not distinct from old_item then skipped_count:=skipped_count+1;results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','skipped','message','No change'));continue; end if;
     if old_item is null then candidate:=jsonb_set(candidate,'{activities}',(candidate->'activities')||jsonb_build_array(item));
     elsif item is null then candidate:=jsonb_set(candidate,'{activities}',(candidate->'activities')-((pos-1)::int));
     else candidate:=jsonb_set(candidate,array['activities',(pos-1)::text],item);end if;
     success_count:=success_count+1;affected:=affected||jsonb_build_array(row_id);results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','ready','title',coalesce(item->>'title',old_item->>'title')));
   exception when others then
     rejected_count:=rejected_count+1;results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','rejected','message',sqlerrm));
   end;
 end loop;
 perform orbit_tenant_internal.validate_activity_provenance(w.payload,candidate);
 perform orbit_tenant_internal.validate_workspace_transition(w.payload,candidate,w.revision,w.revision+1);
 perform orbit_tenant_internal.validate_recovery_document_links(w.payload,candidate);
 if st='active' then perform orbit_tenant_internal.validate_recovery_intray_links(p_subsidiary,w.payload,candidate);end if;
 -- Preview is nonmutating. Existing protected retention cap is respected.
 if success_count>0 and not exists(select 1 from orbit_tenant_internal.unified_recovery_history h where h.source_kind=v_source_kind and h.workspace_key=v_workspace_key and h.revision=w.revision and h.protected) and (select count(*) from orbit_tenant_internal.unified_recovery_history h where h.source_kind=v_source_kind and h.workspace_key=v_workspace_key and h.protected)>=3 then raise exception 'Protected checkpoint limit reached. Review Data recovery before continuing';end if;
 result:=jsonb_build_object('subsidiary_id',p_subsidiary,'revision',w.revision,'request_id',p_request,'confirmation',sig,'ready',success_count,'successful',0,'rejected',rejected_count,'skipped',skipped_count,'rows',results,'operation',p_operation,'affected_ids',affected);
 if p_mode='preview' then return result; end if;
 -- Never silently apply only part of a rejected batch.
 if rejected_count>0 or success_count=0 then return result||jsonb_build_object('executed',false);end if;
 perform orbit_tenant_internal.protect_history_checkpoint(v_source_kind,v_workspace_key,w.revision,w.payload,auth.uid());
 n:=orbit_core_adapter.persist_canonical_workspace(p_subsidiary,w.revision,orbit_core_adapter.canonical_workspace_payload(p_subsidiary,candidate));
 result:=result||jsonb_build_object('executed',true,'successful',success_count,'revision',n,'checkpoint_revision',w.revision);
 perform orbit_tenant_internal.record_subsidiary_audit(actor.email,'admin_activity_batch',jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_request,'signature',sig,'operation',p_operation,'affected_ids',affected,'checkpoint_revision',w.revision,'revision',n,'result',result));
 return result;
end
$fn$;
revoke all on function orbit_tenant_internal.admin_activity_batch(uuid,text,bigint,text,jsonb,uuid,text) from public,anon,authenticated;
grant execute on function orbit_tenant_internal.admin_activity_batch(uuid,text,bigint,text,jsonb,uuid,text) to authenticated;
create or replace function public.orbit_admin_activity_batch_v1(p_subsidiary uuid,p_mode text,p_revision bigint default null,p_operation text default null,p_rows jsonb default null,p_request uuid default null,p_confirmation text default null) returns jsonb language sql set search_path to '' as $fn$
 select orbit_tenant_internal.admin_activity_batch(p_subsidiary,p_mode,p_revision,p_operation,p_rows,p_request,p_confirmation)
$fn$;
revoke all on function public.orbit_admin_activity_batch_v1(uuid,text,bigint,text,jsonb,uuid,text) from public,anon,authenticated;
grant execute on function public.orbit_admin_activity_batch_v1(uuid,text,bigint,text,jsonb,uuid,text) to authenticated;
