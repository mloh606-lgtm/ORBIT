-- Run in an isolated transaction; use three active roster identities, no real business data changed.
begin;
do $test$
declare c public.orbit_allowed_emails; a public.orbit_allowed_emails; outsider public.orbit_allowed_emails; act text:='orbit-test-'||gen_random_uuid(); w jsonb; pos text; eid uuid:=gen_random_uuid(); rid uuid:=gen_random_uuid(); f jsonb; denied boolean; checks int:=0;
begin
 select * into c from public.orbit_allowed_emails where is_active order by member_slot limit 1;
 select * into a from public.orbit_allowed_emails where is_active and member_slot<>c.member_slot order by member_slot limit 1;
 select * into outsider from public.orbit_allowed_emails where is_active and member_slot not in(c.member_slot,a.member_slot) limit 1;
 if outsider.member_slot is null then raise exception 'Test requires three active slots'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',c.email,'role','authenticated')::text,true);
 update public.orbit_workspace set revision=revision+1,payload=jsonb_set(payload,'{activities}',(payload->'activities')||jsonb_build_array(jsonb_build_object('id',act,'title','Timeline test','createdBy','m'||c.member_slot,'ownerId','m'||a.member_slot,'date','2026-12-20','stage','To do','status','Planned'))) where id='main';
 select (ord-1)::text into pos from public.orbit_workspace w cross join lateral jsonb_array_elements(w.payload->'activities') with ordinality v(x,ord) where x->>'id'=act;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',a.email,'role','authenticated')::text,true);
 if public.orbit_activity_update(act,'Progress update','First draft completed',eid) is distinct from eid then raise exception 'Send failed'; end if; checks:=checks+1;
 if public.orbit_activity_update(act,'Progress update','First draft completed',eid) is distinct from eid or (select count(*) from orbit_activity_internal.events where id=eid)<>1 then raise exception 'Retry duplicated update'; end if; checks:=checks+1;
 perform public.orbit_activity_update(act,'Issue','Waiting for figures',gen_random_uuid()); checks:=checks+1;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',c.email,'role','authenticated')::text,true);
 f:=public.orbit_activity_feed(null,0);
 if not f @> jsonb_build_array(jsonb_build_object('id',eid,'unread',true)) then raise exception 'Creator signal missing'; end if; checks:=checks+1;
 perform public.orbit_activity_ack(eid);
 if public.orbit_activity_feed(null,0) @> jsonb_build_array(jsonb_build_object('id',eid)) then raise exception 'Ack did not clear unread'; end if; checks:=checks+1;
 if not public.orbit_activity_feed(act,0) @> jsonb_build_array(jsonb_build_object('id',eid,'unread',false)) then raise exception 'Ack lost history'; end if; checks:=checks+1;
 perform public.orbit_activity_update(act,'Reply','Please include projections',rid);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',a.email,'role','authenticated')::text,true);
 if not public.orbit_activity_feed(null,0) @> jsonb_build_array(jsonb_build_object('id',rid,'unread',true)) then raise exception 'Reply missing'; end if; checks:=checks+1;
 denied:=false; begin perform public.orbit_activity_ack(eid); exception when insufficient_privilege then denied:=true; end; if not denied then raise exception 'Sender acknowledged own update'; end if; checks:=checks+1;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',outsider.email,'role','authenticated')::text,true);
 denied:=false; begin perform public.orbit_activity_feed(act,0); exception when insufficient_privilege then denied:=true; end; if not denied then raise exception 'Outsider read timeline'; end if; checks:=checks+1;
 denied:=false; begin perform public.orbit_activity_update(act,'Reply','Unauthorised',gen_random_uuid()); exception when insufficient_privilege then denied:=true; end; if not denied then raise exception 'Outsider sent update'; end if; checks:=checks+1;
 denied:=false; begin perform public.orbit_activity_ack(rid); exception when insufficient_privilege then denied:=true; end; if not denied then raise exception 'Outsider acknowledged'; end if; checks:=checks+1;
 perform set_config('request.jwt.claims','{}',true);
 denied:=false; begin perform public.orbit_activity_feed(null,0); exception when insufficient_privilege then denied:=true; end; if not denied then raise exception 'Anonymous access'; end if; checks:=checks+1;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',c.email,'role','authenticated')::text,true);
 update public.orbit_workspace set revision=revision+1,payload=jsonb_set(jsonb_set(payload,array['activities',pos,'date'],'"2026-12-21"'),array['activities',pos,'stage'],'"In progress"') where id='main';
 if not public.orbit_activity_feed(act,0) @> '[{"kind":"Deadline changed"},{"kind":"Work started"},{"kind":"Activity created"}]'::jsonb then raise exception 'Lifecycle events missing'; end if; checks:=checks+1;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',a.email,'role','authenticated')::text,true);
 update public.orbit_workspace set revision=revision+1,payload=jsonb_set(jsonb_set(jsonb_set(payload,array['activities',pos,'checklistHistory'],jsonb_build_array(jsonb_build_object('item','x','at',now(),'done',true,'text','Draft','by','m'||a.member_slot))),array['activities',pos,'completion'],jsonb_build_object('id','test-completion','note','Complete')),array['activities',pos,'stage'],'"Done"') where id='main';
 if not public.orbit_activity_feed(act,0) @> '[{"kind":"Checklist updated"},{"kind":"Completion submitted"}]'::jsonb then raise exception 'Completion events missing'; end if; checks:=checks+1;
 if has_table_privilege('authenticated','orbit_activity_internal.events','insert') or has_table_privilege('authenticated','orbit_activity_internal.receipts','update') or has_function_privilege('anon','public.orbit_activity_feed(text,integer)','execute') or not has_function_privilege('authenticated','public.orbit_activity_update(text,text,text,uuid)','execute') then raise exception 'Privilege boundary wrong'; end if; checks:=checks+1;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',gen_random_uuid(),'email',c.email,'role','authenticated')::text,true);
 update public.orbit_workspace set revision=revision+1,payload=jsonb_set(payload,array['activities',pos,'stage'],'"To do"') where id='main';
 if not public.orbit_activity_feed(act,0) @> '[{"kind":"Returned for further work"}]'::jsonb then raise exception 'Return event missing'; end if; checks:=checks+1;
 perform set_config('orbit.timeline.test_result',checks||' checks passed',true);
end $test$;
select current_setting('orbit.timeline.test_result') as result;

rollback;
