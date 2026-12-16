CREATE OR REPLACE FUNCTION public.orbit_executive_nudge(p_activity text, p_kind text, p_message text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot into slot from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin';
if auth.uid() is null or slot is null then raise exception 'Administrator required' using errcode='42501'; end if;
if p_kind not in ('Update','Verify','Focus') or length(btrim(coalesce(p_message,''))) not between 1 and 2000 then raise exception 'Invalid nudge'; end if;
select * into w from public.orbit_workspace where id='main' for update;
select v,ord-1 into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as x(v,ord) where v->>'id'=p_activity;
if a is null then raise exception 'Activity unavailable'; end if;
if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is closed; use formal verification instead'; end if;
recipient=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
if not exists(select 1 from public.orbit_allowed_emails where 'm'||member_slot=recipient and is_active) then raise exception 'No active accountable person'; end if;
if exists(select 1 from jsonb_array_elements(coalesce(a->'nudges','[]'::jsonb)) v where v->>'to'=recipient and (coalesce(v->>'seen','false')='false' or (v->>'at')::timestamptz>stamp-interval '24 hours')) then raise exception 'A nudge is pending or was sent within 24 hours'; end if;
nid=gen_random_uuid()::text;
n=jsonb_build_object('id',nid,'to',recipient,'from','m'||slot,'at',stamp,'availableAt',stamp,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source','FOREWARD');
perform public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'nudges'],coalesce(a->'nudges','[]'::jsonb)||jsonb_build_array(n)));
return nid;
end;$function$
;
