do $test$
declare c jsonb; n jsonb; payload jsonb; rejected boolean; mode text;
begin
 c:='{"id":"customer-1","name":"Fictional Company","createdBy":"m2","createdAt":"2026-01-01","relationshipOwner":"m2","opportunities":[{"id":"opp-1"}],"contacts":[{"name":"Contact"}],"notes":"Existing"}';
 n:=orbit_tenant_internal.admin_customer_profile(c,'{"id":"customer-1","name":"Updated","notes":""}','m1',null);
 if n-'name'-'notes' is distinct from c-'name'-'notes' or n->>'name'<>'Updated' or n->>'notes'<>'' then raise exception 'Update parity failed';end if;
 n:=orbit_tenant_internal.admin_customer_profile(null,'{"id":"new","name":"New fictional company"}','m1',null);
 if n->>'createdBy'<>'m1' or n->>'relationshipOwner'<>'m1' or n->>'status'<>'Prospect' then raise exception 'New attribution failed';end if;
 n:=orbit_tenant_internal.admin_customer_profile(c,'{"id":"customer-1","relationshipOwner":"new-id"}','m1','m3');
 if n->>'relationshipOwner'<>'m3' or n->>'createdBy'<>'m2' then raise exception 'Owner attribution failed';end if;
 foreach mode in array array['{"id":"customer-1","opportunities":[]}','{"id":"customer-1","createdBy":"m1"}','{"id":"customer-1","name":""}','{"id":"customer-1","status":"Invalid"}','{"id":"customer-1","email":"bad"}','{"id":"customer-1","relationshipOwner":"invalid"}','{"id":"customer-1","website":"javascript:alert(1)"}','{"id":"customer-1","notes":42}'] loop
  rejected:=false;
  begin perform orbit_tenant_internal.admin_customer_profile(c,mode::jsonb,'m1',null); exception when others then rejected:=true;end;
  if not rejected then raise exception 'Invalid input accepted: %',mode;end if;
 end loop;
 payload:=jsonb_build_object('customers',jsonb_build_array(c));
 if not orbit_tenant_internal.admin_customer_has_links(payload,c) then raise exception 'Opportunity protection failed';end if;
 c:=c-'opportunities'; payload:=jsonb_build_object('customers',jsonb_build_array(c),'notes',jsonb_build_array(jsonb_build_object('customerId','customer-1')));
 if not orbit_tenant_internal.admin_customer_has_links(payload,c) then raise exception 'Notes link protection failed';end if;
 payload:=jsonb_build_object('customers',jsonb_build_array(c),'projects',jsonb_build_array(jsonb_build_object('customer_id','customer-1')));
 if not orbit_tenant_internal.admin_customer_has_links(payload,c) then raise exception 'Project link protection failed';end if;
 if orbit_tenant_internal.admin_customer_has_links(jsonb_build_object('customers',jsonb_build_array(c)),c) then raise exception 'Unlinked customer false positive';end if;
 foreach mode in array array['list','export','preview','execute','release_checkpoint'] loop
   rejected:=false;
   begin perform public.orbit_admin_customer_batch_v1('d47db903-1ffc-43ce-adad-4e1b15892479',mode); exception when insufficient_privilege then rejected:=true;end;
   if not rejected then raise exception 'Unauthenticated % unexpectedly allowed',mode;end if;
 end loop;
 if has_function_privilege('anon','public.orbit_admin_customer_batch_v1(uuid,text,bigint,text,jsonb,uuid,text)','execute') or not has_function_privilege('authenticated','public.orbit_admin_customer_batch_v1(uuid,text,bigint,text,jsonb,uuid,text)','execute') or has_function_privilege('authenticated','orbit_tenant_internal.admin_customer_profile(jsonb,jsonb,text,text)','execute') or has_function_privilege('authenticated','orbit_tenant_internal.admin_customer_has_links(jsonb,jsonb)','execute') then raise exception 'Unexpected grants';end if;
end $test$;
select 'PASS: profile, nested preservation, references, five unauthenticated modes and grants' as result;