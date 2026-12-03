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
  const adminDb=createClient(url,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||anon,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:member,error:memberError}=await adminDb.from("orbit_allowed_emails").select("role,is_active").eq("email",user.email.toLowerCase()).single();
  if(memberError||!member?.is_active||member.role!=="admin")return json({error:"Only ORBIT administrators may synchronise Google Calendar"},403);
  if(!gasUrl||!secret||!service)return json({error:"Google Calendar bridge is not configured on Supabase"},503);
  if(!/^https:\/\/script\.google\.com\/macros\/s\/[\w-]+\/exec$/.test(gasUrl))return json({error:"Invalid Apps Script deployment URL"},503);
  const monthBack=new Date();monthBack.setUTCMonth(monthBack.getUTCMonth()-3);
  const monthForward=new Date();monthForward.setUTCMonth(monthForward.getUTCMonth()+12);
  const from=monthBack.toISOString(),to=monthForward.toISOString();
  // Google Apps Script redirects output to googleusercontent.com. Fetch follows redirects.
  const response=await fetch(gasUrl,{method:"POST",headers:{"content-type":"text/plain"},body:JSON.stringify({secret,from,to}),redirect:"follow",signal:AbortSignal.timeout(50000)});
  if(!response.ok)return json({error:"Google bridge returned HTTP "+response.status},502);
  const payload=await response.json();
  if(payload.ok!==true||!Array.isArray(payload.events))return json({error:"Google bridge failed: "+String(payload.error||"Invalid response")},502);
  if(payload.calendarId!=="song.recruit@gmail.com")return json({error:"Unexpected calendar"},502);
  if(payload.events.length>50000)return json({error:"Too many events"},502);
  const db=createClient(url,service,{auth:{autoRefreshToken:false,persistSession:false}});
  const run=crypto.randomUUID();
  const rows=payload.events.map((ev:any)=>{
    if(typeof ev.id!=="string"||!ev.id||!ev.start||!ev.end)throw Error("Invalid Google event");
    let start=String(ev.start),end=String(ev.end);
    if(ev.allDay){start+="T00:00:00+08:00";end+="T00:00:00+08:00"}
    const startDate=new Date(start),endDate=new Date(end);
    if(!Number.isFinite(+startDate)||!Number.isFinite(+endDate)||endDate<=startDate)throw Error("Bad event dates");
    return {id:payload.calendarId+"|"+ev.id,calendar_id:payload.calendarId,google_event_id:ev.id,
      title:String(ev.title||"Busy").slice(0,300),start_at:startDate.toISOString(),end_at:endDate.toISOString(),
      all_day:!!ev.allDay,location:String(ev.location||"").slice(0,500),description:"",
      google_url:String(ev.url||"").slice(0,1000),last_seen_run:run,updated_at:new Date().toISOString()};
  });
  // Upsert only Google-owned columns: never overwrite project_id, owner_slot or internal_notes.
  for(let n=0;n<rows.length;n+=250){
   const {error}=await db.from("orbit_google_events").upsert(rows.slice(n,n+250),{onConflict:"id"});
   if(error)throw Error("Import failed: "+error.message);
  }
  // Remove stale imported events only inside the completed snapshot window.
  // If remote fetch failed, no deletion occurs.
  const {data:stale,error:staleError}=await db.from("orbit_google_events").select("id")
    .eq("calendar_id",payload.calendarId).gte("start_at",from).lt("start_at",to).neq("last_seen_run",run).limit(10000);
  if(staleError)throw Error(staleError.message);
  let removed=0;
  for(let n=0;n<(stale||[]).length;n+=250){
   const ids=stale!.slice(n,n+250).map((x:any)=>x.id);
   const {error}=await db.from("orbit_google_events").delete().in("id",ids);
   if(error)throw Error(error.message);
   removed+=ids.length;
  }
  return json({ok:true,imported:rows.length,removed,at:new Date().toISOString(),timeZone:TZ});
 }catch(e){console.error("orbit-google-sync",e);return json({error:String((e as Error).message||e)},500)}
});
