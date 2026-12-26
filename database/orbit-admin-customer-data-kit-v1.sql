-- Customer adapter for the existing ORBIT Data Management Kit.
-- Pure profile validation: no writes, no privilege elevation.
create or replace function orbit_tenant_internal.admin_customer_profile(p_old jsonb,p_row jsonb,p_actor text,p_owner text)
returns jsonb language plpgsql set search_path to '' as $profile$
declare item jsonb; k text; v text;
begin
 if jsonb_typeof(p_row) is distinct from 'object' or p_row-array['id','name','contact','email','phone','status','notes','industry','website','relationshipOwner','address']<>'{}' then raise exception 'Unknown or protected customer field'; end if;
 item:=coalesce(p_old,jsonb_build_object('id',p_row->>'id','name','','contact','','email','','phone','','status','Prospect','notes','','industry','','website','','address','','relationshipOwner',p_actor,'createdBy',p_actor,'createdAt',now(),'contacts','[]'::jsonb,'opportunities','[]'::jsonb));
 for k,v in select key,value#>>'{}' from jsonb_each(p_row-'id') loop
   if jsonb_typeof(p_row->k) is distinct from 'string' then raise exception 'Field % must be text',k; end if;
   v:=btrim(v);
   if k='name' and length(v) not between 1 and 500 then raise exception 'Name must contain 1–500 characters';
   elsif k='status' and v not in ('Prospect','Active','On hold','Closed') then raise exception 'Invalid relationship status';
   elsif k='email' and v<>'' and (length(v)>254 or v!~'^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$') then raise exception 'Invalid email address';
   elsif k='phone' and length(v)>100 then raise exception 'Phone exceeds 100 characters';
   elsif k in ('notes','address') and length(v)>4000 then raise exception 'Field % exceeds 4000 characters',k;
   elsif k in ('contact','industry','website') and length(v)>500 then raise exception 'Field % exceeds 500 characters',k;
   elsif k='website' and v<>'' and v~*'^[a-z][a-z0-9+.-]*:' and v!~*'^https?://' then raise exception 'Website must use HTTP or HTTPS';
   elsif k='relationshipOwner' then if p_owner is null then raise exception 'Owner is not an active member of this subsidiary';end if; v:=p_owner;
   end if;
   item:=item||jsonb_build_object(k,v);
 end loop;
 if length(btrim(coalesce(item->>'name',''))) not between 1 and 500 then raise exception 'Customer name required';end if;
 if p_old is null and coalesce(item->>'relationshipOwner','')='' then raise exception 'New customer requires a relationship owner';end if;
 return item;
end
$profile$;
revoke all on function orbit_tenant_internal.admin_customer_profile(jsonb,jsonb,text,text) from public,anon,authenticated;

-- Check relationships in the entire candidate workspace (not just activities).
create or replace function orbit_tenant_internal.admin_customer_has_links(p_payload jsonb,p_customer jsonb)
returns boolean language sql immutable set search_path to '' as $links$
 select coalesce(p_customer->'opportunities','[]') not in ('[]','null')
 or jsonb_path_exists(p_payload-'customers','$.**.customerId ? (@ == $id)',jsonb_build_object('id',p_customer->>'id'))
 or jsonb_path_exists(p_payload-'customers','$.**.customer_id ? (@ == $id)',jsonb_build_object('id',p_customer->>'id'))
 or exists(select 1 from jsonb_array_elements(p_payload->'customers') c where c->>'id'<>p_customer->>'id' and (jsonb_path_exists(c,'$.**.customerId ? (@ == $id)',jsonb_build_object('id',p_customer->>'id')) or jsonb_path_exists(c,'$.**.customer_id ? (@ == $id)',jsonb_build_object('id',p_customer->>'id'))))
$links$;
revoke all on function orbit_tenant_internal.admin_customer_has_links(jsonb,jsonb) from public,anon,authenticated;
CREATE OR REPLACE FUNCTION orbit_tenant_internal.admin_customer_batch(p_subsidiary uuid, p_mode text, p_revision bigint, p_operation text, p_rows jsonb, p_request uuid, p_confirmation text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '5s'
AS $function$
declare actor record; w record; st text; candidate jsonb; items jsonb; row_data jsonb; old_item jsonb; item jsonb; row_id text; pos bigint; mid text; owner_slot text; results jsonb:='[]'; affected jsonb:='[]'; seen_ids text[]:='{}'; success_count int:=0; rejected_count int:=0; skipped_count int:=0; n bigint; sig text; saved jsonb; v_source_kind text; v_workspace_key text; idx int:=0; roster jsonb; snapshot jsonb; result jsonb;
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
   return orbit_tenant_internal.admin_activity_batch(p_subsidiary,p_mode,p_revision,p_operation,p_rows,p_request,p_confirmation);
 end if;
 if p_mode in ('list','export') then
   snapshot:=orbit_tenant_internal.read_snapshot(p_subsidiary);
   select coalesce(jsonb_agg(case when coalesce(a->>'relationshipOwner','')='' then a else jsonb_set(a,'{relationshipOwner}',to_jsonb(orbit_core_adapter.people_id(p_subsidiary,a->>'relationshipOwner'))) end order by ord),'[]') into items from jsonb_array_elements(snapshot->'payload'->'customers') with ordinality t(a,ord);
   select coalesce(jsonb_agg(jsonb_build_object('id',i.people_id,'name',i.display_name) order by i.display_name),'[]') into roster from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary and m.active and m.persona<>'observer' and i.auth_user_id is not null and m.member_slot is not null;
   if p_mode='export' then
     if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows)=0 or p_revision is distinct from (snapshot->>'revision')::bigint then raise exception 'Select records and refresh the current revision'; end if;
     select coalesce(jsonb_agg(a),'[]') into items from jsonb_array_elements(items) a where p_rows ? (a->>'id');
     if jsonb_array_length(items)<>jsonb_array_length(p_rows) then raise exception 'Invalid or duplicate export record ID'; end if;
     perform orbit_tenant_internal.record_subsidiary_audit(actor.email,'admin_customer_export',jsonb_build_object('subsidiary_id',p_subsidiary,'revision',p_revision,'ids',p_rows));
   end if;
   return jsonb_build_object('subsidiary_id',p_subsidiary,'revision',snapshot->'revision','customers',items,'roster',roster,'actor_id',orbit_core_adapter.people_id(p_subsidiary,mid),'checkpoints',(select coalesce(jsonb_agg(jsonb_build_object('revision',h.revision,'saved_at',h.saved_at) order by h.revision desc),'[]') from orbit_tenant_internal.unified_recovery_history h where h.source_kind=v_source_kind and h.workspace_key=v_workspace_key and h.protected));
 end if;
 if p_operation is null or p_operation not in ('import','update','delete') or p_request is null or p_revision is null or jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 100 or pg_column_size(p_rows)>750000 then raise exception 'Invalid batch: 1–100 rows and a current revision required'; end if;
 sig:=md5(jsonb_build_array('customers',p_subsidiary,p_revision,p_operation,p_rows,p_request,auth.uid())::text);
 if p_mode='execute' and p_confirmation is distinct from sig then raise exception 'Preview and confirmation required'; end if;
 select * into strict w from orbit_tenant_internal.lock_activity_workspace(p_subsidiary);
 if p_mode='execute' then
   select a.details into saved from orbit_tenant_internal.audit a where a.action='admin_customer_batch' and a.attributed_subsidiary_id=p_subsidiary and a.details->>'request_id'=p_request::text limit 1;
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
     if jsonb_typeof(row_data) is distinct from 'object' or jsonb_typeof(row_data->'id') is distinct from 'string' or row_id is null or row_id!~'^[A-Za-z0-9_-]{1,200}$' then raise exception 'Valid permanent record ID required'; end if;
     if row_id=any(seen_ids) then raise exception 'Duplicate record ID in file'; end if;
     seen_ids:=array_append(seen_ids,row_id);
     if p_operation='delete' and row_data-'id'<>'{}' then raise exception 'Only record ID allowed for deletion'; end if;
     if p_operation in ('import','update') and row_data-array['id','name','contact','email','phone','status','notes','industry','website','relationshipOwner','address']<>'{}' then raise exception 'Unknown or protected field';end if;
     select t.a,t.i into old_item,pos from jsonb_array_elements(candidate->'customers') with ordinality t(a,i) where t.a->>'id'=row_id;
     if p_operation='import' and old_item is not null then
       skipped_count:=skipped_count+1; results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','skipped','message','Record ID already exists')); continue;
     elsif p_operation<>'import' and old_item is null then raise exception 'Record does not exist in this subsidiary'; end if;
     if p_operation='delete' then
       if orbit_tenant_internal.admin_customer_has_links(candidate,old_item) then raise exception 'Customer has related records or opportunities; close the relationship instead'; end if;
       -- The historical document and calendar tables are shared/legacy; conservatively
       -- protect any matching ID rather than risk orphaning a cross-register link.
       if exists(select 1 from public.orbit_documents d where d.customer_id=row_id) or exists(select 1 from public.orbit_google_events e where e.customer_id=row_id) then raise exception 'Customer has related documents or calendar events';end if;
       item:=null;
     else
       owner_slot:=null;
       if row_data?'relationshipOwner' then
         if row_data->>'relationshipOwner'='' and p_operation='update' then owner_slot:='';
         elsif row_data->>'relationshipOwner'~*'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
           select 'm'||m.member_slot into owner_slot from orbit_tenant_internal.memberships m join orbit_tenant_internal.identities i using(email) where m.subsidiary_id=p_subsidiary and m.people_id=(row_data->>'relationshipOwner')::uuid and m.active and m.persona<>'observer' and i.auth_user_id is not null and m.member_slot is not null for share of m,i;
         end if;
       end if;
       item:=orbit_tenant_internal.admin_customer_profile(old_item,row_data,mid,owner_slot);
       if coalesce(item->>'relationshipOwner','')<>'' and (p_operation='import' or row_data?'relationshipOwner') and not exists(select 1 from jsonb_array_elements(candidate->'members') m where m->>'id'=item->>'relationshipOwner') then raise exception 'Owner reference missing';end if;
       if (old_item is null or lower(btrim(old_item->>'name')) is distinct from lower(btrim(item->>'name'))) and exists(select 1 from jsonb_array_elements(candidate->'customers') c where c->>'id'<>row_id and lower(btrim(c->>'name'))=lower(btrim(item->>'name'))) then
         if p_operation='import' then skipped_count:=skipped_count+1;results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','skipped','message','Customer name already exists'));continue;else raise exception 'Duplicate customer name';end if;
       end if;
     end if;
     if item is not distinct from old_item then skipped_count:=skipped_count+1;results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','skipped','message','No change'));continue; end if;
     if old_item is null then candidate:=jsonb_set(candidate,'{customers}',(candidate->'customers')||jsonb_build_array(item));
     elsif item is null then candidate:=jsonb_set(candidate,'{customers}',(candidate->'customers')-((pos-1)::int));
     else candidate:=jsonb_set(candidate,array['customers',(pos-1)::text],item);end if;
     success_count:=success_count+1;affected:=affected||jsonb_build_array(row_id);results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','ready','title',coalesce(item->>'name',old_item->>'name')));
   exception when others then
     rejected_count:=rejected_count+1;results:=results||jsonb_build_array(jsonb_build_object('row',idx,'id',row_id,'status','rejected','message',sqlerrm));
   end;
 end loop;
 if candidate-'customers' is distinct from w.payload-'customers' then raise exception 'Unrelated workspace data changed';end if;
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
 perform orbit_tenant_internal.record_subsidiary_audit(actor.email,'admin_customer_batch',jsonb_build_object('subsidiary_id',p_subsidiary,'request_id',p_request,'signature',sig,'operation',p_operation,'affected_ids',affected,'checkpoint_revision',w.revision,'revision',n,'result',result));
 return result;
end
$function$
;
revoke all on function orbit_tenant_internal.admin_customer_batch(uuid,text,bigint,text,jsonb,uuid,text) from public,anon,authenticated;
grant execute on function orbit_tenant_internal.admin_customer_batch(uuid,text,bigint,text,jsonb,uuid,text) to authenticated;
create or replace function public.orbit_admin_customer_batch_v1(p_subsidiary uuid,p_mode text,p_revision bigint default null,p_operation text default null,p_rows jsonb default null,p_request uuid default null,p_confirmation text default null) returns jsonb language sql set search_path to '' as $fn$
 select orbit_tenant_internal.admin_customer_batch(p_subsidiary,p_mode,p_revision,p_operation,p_rows,p_request,p_confirmation)
$fn$;
revoke all on function public.orbit_admin_customer_batch_v1(uuid,text,bigint,text,jsonb,uuid,text) from public,anon,authenticated;
grant execute on function public.orbit_admin_customer_batch_v1(uuid,text,bigint,text,jsonb,uuid,text) to authenticated;
