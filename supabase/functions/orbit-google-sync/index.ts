import { createClient } from "npm:@supabase/supabase-js@2.95.3";
const TZ="Asia/Kuala_Lumpur";
const json=(obj:unknown,status=200)=>new Response(JSON.stringify(obj),{status,headers:{"content-type":"application/json","access-control-allow-origin":"*","access-control-allow-headers":"authorization,apikey,content-type","access-control-allow-methods":"POST,OPTIONS"}});
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return json({});
 if(req.method!=="POST")return json({error:"Method not allowed"},405);
 try{
  const url=Deno.env.get("SUPABASE_URL")!, anon=Deno.env.get("SUPABASE_ANON_KEY")!;
  const service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const gasUrl=Deno.env.get("ORBIT_GAS_URL"),secret=Deno.env.get("ORBIT_GAS_SECRET");
  const jwt=(req.headers.get("Authorization")||"").replace(/^Bearer\s+/i,"");
  if(!jwt)return json({error:"Sign in required"},401);
  const auth=createClient(url,anon);
  const {data:{user},error:authError}=await auth.auth.getUser(jwt);
  if(authError||!user?.email)return json({error:"Invalid session"},401);
  // The signed-in user's RLS policy allows reading their own allowlist role.
  // Keep the service role reserved for the atomic calendar import.
  const adminDb=createClient(url,anon,{global:{headers:{Authorization:"Bearer "+jwt}},auth:{persistSession:false,autoRefreshToken:false}});
  const {data:member,error:memberError}=await adminDb.from("orbit_allowed_emails").select("role,is_active").eq("email",user.email.toLowerCase()).single();
  if(memberError||!member?.is_active||member.role!=="admin")return json({error:"Only ORBIT administrators may synchronise Google Calendar"},403);
  if(!gasUrl||!secret||!service)return json({error:"Google Calendar bridge is not configured on Supabase"},503);
  if(!/^https:\/\/script\.google\.com\/macros\/s\/[\w-]+\/exec$/.test(gasUrl))return json({error:"Invalid Apps Script deployment URL"},503);
  const monthBack=new Date();monthBack.setUTCMonth(monthBack.getUTCMonth()-3);
  const monthForward=new Date();monthForward.setUTCMonth(monthForward.getUTCMonth()+3);
  const from=monthBack.toISOString(),to=monthForward.toISOString();
  // Google Apps Script redirects output to googleusercontent.com. Fetch follows redirects.
  const response=await fetch(gasUrl,{method:"POST",headers:{"content-type":"text/plain"},body:JSON.stringify({secret,from,to}),redirect:"follow",signal:AbortSignal.timeout(50000)});
  if(!response.ok)return json({error:"Google bridge returned HTTP "+response.status},502);
  const payload=await response.json();
  if(payload.ok!==true||!Array.isArray(payload.events))return json({error:"Google bridge failed: "+String(payload.error||"Invalid response")},502);
  if(payload.calendarId!=="song.recruit@gmail.com")return json({error:"Unexpected calendar"},502);
  if(payload.events.length>50000)return json({error:"Too many events"},502);
  const db=createClient(url,service,{auth:{autoRefreshToken:false,persistSession:false}});
  const rows=payload.events.map((ev:any)=>{
    if(typeof ev.id!=="string"||!ev.id||!ev.start||!ev.end)throw Error("Invalid Google event");
    const start=ev.allDay?String(ev.start)+"T00:00:00+08:00":String(ev.start);
    const end=ev.allDay?String(ev.end)+"T00:00:00+08:00":String(ev.end);
    const a=new Date(start),b=new Date(end);
    if(!Number.isFinite(+a)||!Number.isFinite(+b)||b<=a)throw Error("Invalid Google event time");
    return {id:payload.calendarId+"|"+ev.id,google_event_id:ev.id,
      title:String(ev.title||"Busy").slice(0,300),start_at:a.toISOString(),end_at:b.toISOString(),
      all_day:!!ev.allDay,location:String(ev.location||"").slice(0,500),description:"",
      google_url:String(ev.url||"").slice(0,1000)};
  });
  const unique=new Set(rows.map((x:any)=>x.id));
  if(unique.size!==rows.length)throw Error("Duplicate Google identifiers in bridge payload");
  // Single database transaction. Only Google-managed fields are replaced;
  // project_id, customer_id, owner_slot, and internal_notes always survive updates.
  const {data:result,error}=await db.rpc("orbit_apply_google_events",{
    p_calendar_id:payload.calendarId,p_from:from,p_to:to,p_events:rows
  });
  if(error)throw Error("Atomic calendar import failed: "+error.message);
  return json({ok:true,imported:result.imported,removed:result.removed,at:new Date().toISOString(),timeZone:TZ});
 }catch(e){console.error("orbit-google-sync",e);return json({error:String((e as Error).message||e)},500)}
});
