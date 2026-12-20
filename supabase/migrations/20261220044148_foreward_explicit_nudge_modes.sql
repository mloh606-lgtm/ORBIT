CREATE OR REPLACE FUNCTION public.orbit_executive_nudge_v2(p_activity text, p_kind text, p_message text, p_mode text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare w public.orbit_workspace%rowtype; a jsonb; idx integer; slot integer; executive text; pending boolean; recent boolean; recipient text; n jsonb; nid text; stamp timestamptz:=now();
begin
select member_slot, executive_role into slot, executive from public.orbit_allowed_emails where email=lower(auth.jwt()->>'email') and is_active and role='admin' and executive_role in ('ceo','coo');
if auth.uid() is null or slot is null then raise exception 'CEO or COO authorisation required' using errcode='42501'; end if;
if p_kind is null or p_kind not in ('Update','Verify','Focus') or length(btrim(coalesce(p_message,''))) not between 1 and 2000 then raise exception 'Invalid nudge'; end if;
if p_mode is null or p_mode not in ('standard','custom','ceo_override') then raise exception 'Invalid nudge mode'; end if;
if p_mode <> 'standard' and p_kind <> 'Focus' then raise exception 'Override applies only to Nudges'; end if;
if p_mode = 'ceo_override' and executive <> 'ceo' then raise exception 'CEO override requires CEO authorisation' using errcode='42501'; end if;
select * into w from public.orbit_workspace where id='main' for update;
select v,ord-1 into a,idx from jsonb_array_elements(w.payload->'activities') with ordinality as x(v,ord) where v->>'id'=p_activity;
if a is null then raise exception 'Activity unavailable'; end if;
if lower(coalesce(a->>'status','')) in ('done','complete','completed','closed','cancelled','canceled','archived') or lower(coalesce(a->>'stage','')) in ('done','complete','completed','closed','cancelled','canceled','archived') then raise exception 'Activity is closed; use formal verification instead'; end if;
recipient=coalesce(nullif(a->>'ownerId',''),a->>'createdBy');
if not exists(select 1 from public.orbit_allowed_emails where 'm'||member_slot=recipient and is_active) then raise exception 'No active accountable person'; end if;
select coalesce(bool_or(coalesce(v->>'seen','false')='false'),false), coalesce(bool_or((v->>'at')::timestamptz>stamp-interval '24 hours'),false) into pending,recent from jsonb_array_elements(coalesce(a->'nudges','[]'::jsonb)) v where v->>'to'=recipient;
if p_mode='standard' and (pending or recent) then raise exception 'A nudge is pending or was sent within 24 hours'; end if;
nid=gen_random_uuid()::text;
n=jsonb_build_object('id',nid,'to',recipient,'from','m'||slot,'at',stamp,'availableAt',stamp,'seen',false,'kind',p_kind,'accountability',false,'reason',btrim(p_message),'source','FOREWARD','sendMode',p_mode);
perform public.orbit_write_workspace(w.revision,jsonb_set(w.payload,array['activities',idx::text,'nudges'],coalesce(a->'nudges','[]'::jsonb)||jsonb_build_array(n)));
return jsonb_build_object('id',nid,'pending',pending,'recent',recent);
end;$function$;

revoke all on function public.orbit_executive_nudge_v2(text,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.orbit_executive_nudge_v2(text,text,text,text) to authenticated;
CREATE OR REPLACE FUNCTION public.foreward_bootstrap_v1()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  result jsonb;
BEGIN
  IF (SELECT auth.uid()) IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.orbit_allowed_emails
    WHERE email = lower((SELECT auth.jwt()) ->> 'email')
      AND is_active = true AND role = 'admin'
  ) THEN
    RETURN jsonb_build_object('authorized', false);
  END IF;
  SELECT jsonb_build_object(
    'authorized', true,
    'executive_role', (SELECT executive_role FROM public.orbit_allowed_emails WHERE email=lower((SELECT auth.jwt())->>'email') AND is_active AND role='admin'),
    'workspace', (SELECT payload FROM public.orbit_workspace WHERE id = 'main'),
    'tray', COALESCE((
      SELECT jsonb_agg(to_jsonb(t) ORDER BY t.created_at DESC, t.id DESC)
      FROM (SELECT id,title,description,status,category,start_date,due_date,created_at,assigned_slot FROM public.orbit_intray) t
    ), '[]'::jsonb),
    'commitments', COALESCE((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.request_id) FROM public.orbit_direction_commitments c), '[]'::jsonb),
    'outcomes', COALESCE((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.request_id) FROM public.orbit_direction_outcomes o), '[]'::jsonb),
    'organisation', (SELECT to_jsonb(p) FROM (
      SELECT organisation_name,workspace_name,business_type,customer_label,project_label,activity_label,skin_id,base_currency,pipeline_config
      FROM public.orbit_organisation WHERE id = true
    ) p)
  ) INTO result;
  RETURN result;
END;
$function$;
