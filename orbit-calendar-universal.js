/* ORBIT MONOLITH calendar preview. The legacy importer remains independent. */
(()=>{"use strict";
const KEY="orbit.calendar.pkce.v1", TZ="Asia/Kuala_Lumpur";
let callback=null, current=null, dialog=null;
const readPending=()=>{try{return JSON.parse(sessionStorage.getItem(KEY)||"null")}catch{return null}};
const clearPending=()=>{try{sessionStorage.removeItem(KEY)}catch{}};
const fresh=p=>p&&Number.isFinite(p.at)&&Date.now()-p.at>=0&&Date.now()-p.at<600000;
const uuid=x=>typeof x==="string"&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
const b64=a=>btoa(String.fromCharCode(...new Uint8Array(a))).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/,"");
const loc=new URL(location.href), pending=readPending();
if(fresh(pending)&&uuid(pending.sid)&&loc.searchParams.get("state")===pending.state&&(loc.searchParams.has("code")||loc.searchParams.has("error"))){
 callback={pending,code:loc.searchParams.get("code"),error:loc.searchParams.get("error")};
 for(const k of ["code","state","scope","authuser","prompt","error","error_description","hd"])loc.searchParams.delete(k);
 loc.searchParams.set("subsidiary",pending.sid);history.replaceState(history.state,"",loc.href);
}
function alive(c){const now=c.context();return current===c&&now?.ready&&now.sid===c.sid&&now.user===c.user&&now.epoch===c.epoch}
function check(c){if(!alive(c))throw Error("Workspace or sign-in changed. Reopen Calendar.")}
async function rpc(c,name,args={}){
 check(c);const {data,error}=await c.client.rpc(name,{p_subsidiary:c.sid,...args});check(c);
 if(error)throw Error(error.message||"Request failed");return data;
}
async function edge(c,name,body){
 check(c);const {data,error}=await c.client.functions.invoke(name,{body:{subsidiary:c.sid,...body}});check(c);
 if(error||data?.error){let message=data?.error||error?.message||"Request failed";try{message=(await error?.context?.json())?.error||message}catch{}throw Error(message)}return data;
}
const el=(tag,txt)=>{const n=document.createElement(tag);if(txt!==undefined)n.textContent=txt;return n};
const button=(txt,fn)=>{const n=el("button",txt);n.type="button";n.className="btn mini";n.addEventListener("click",fn);return n};
const dayNext=d=>new Date(Date.parse(d+"T00:00:00Z")+86400000).toISOString().slice(0,10);
const range=(from,to)=>({p_from:from+"T00:00:00+08:00",p_to:dayNext(to)+"T00:00:00+08:00"});
const fmt=new Intl.DateTimeFormat("en-MY",{timeZone:TZ,dateStyle:"medium",timeStyle:"short"});
const when=e=>e.all_day?String(e.start_at).slice(0,10)+" · All day":fmt.format(new Date(e.start_at));
function close(){dialog?.remove();dialog=null}
function disconnect(){close();current=null}
async function begin(c,label){
 const verifier=b64(crypto.getRandomValues(new Uint8Array(32))),challenge=b64(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(verifier)));
 const x=await edge(c,"orbit-google-oauth",{action:"begin",challenge});
 if(!uuid(x?.state))throw Error("Invalid OAuth response");
 const u=new URL(x.url), redirect=new URL(u.searchParams.get("redirect_uri"));
 if(u.origin!=="https://accounts.google.com"||u.pathname!=="/o/oauth2/v2/auth"||u.searchParams.get("state")!==x.state||u.searchParams.get("code_challenge")!==challenge||redirect.origin!==location.origin||!(/\/(?:index\.html)?$/.test(redirect.pathname)))throw Error("OAuth callback is not configured for this ORBIT origin");
 sessionStorage.setItem(KEY,JSON.stringify({sid:c.sid,user:c.user,state:x.state,verifier,label,at:Date.now()}));location.assign(u.href);
}
async function connect(client,context){
 disconnect();const x=context();if(!x?.ready||!uuid(x.sid))return;
 const c=current={client,context,sid:x.sid,user:x.user,epoch:x.epoch};
 if(!callback)return;
 const p=callback;callback=null;clearPending();
 let message;
 try{
  if(!fresh(p.pending)||p.pending.sid!==c.sid||p.pending.user!==c.user||x.persona!=="admin")throw Error("OAuth session no longer matches this administrator and workspace");
  if(p.error||!p.code)throw Error("Google authorisation was cancelled");
  const result=await edge(c,"orbit-google-oauth",{action:"exchange",state:p.pending.state,code:p.code,verifier:p.pending.verifier,label:p.pending.label});
  if(!uuid(result?.connection_id))throw Error("Connection was not confirmed");
  message="Google account connected. Discover calendars and select the sources to sync.";
 }catch(e){message=e.message}
 if(alive(c))open(message);
}
function open(initial=""){
 const c=current;if(!c||!alive(c))return;
 close();const d=el("dialog");dialog=d;
 d.style.cssText="width:min(720px,calc(100vw - 32px));max-height:90vh;overflow:auto;border:1px solid #d8d5e7;border-radius:14px;padding:20px;color:inherit;background:var(--panel,#fff);box-sizing:border-box";
 d.className="orbit-calendar-polished";const style=el("style");style.textContent=`
.orbit-calendar-polished{font:inherit;font-size:14px;line-height:1.5;box-shadow:0 20px 70px #16132b30}
.orbit-calendar-polished::backdrop{background:#16132b55}
.orbit-calendar-polished h2{font-size:21px;margin:0;letter-spacing:-.4px}
.orbit-calendar-polished h3{font-size:15px;margin:18px 0 10px}
.orbit-calendar-polished p{margin:8px 0;color:var(--muted,#64677a)}
.orbit-calendar-polished input,.orbit-calendar-polished select,.orbit-calendar-polished textarea{font:inherit;color:inherit;background:var(--panel,#fff);border:1px solid #d8d5e7;border-radius:8px;padding:8px;min-width:0;box-sizing:border-box}
.orbit-calendar-polished label{display:flex;flex-direction:column;gap:4px;font-size:12px;color:var(--muted,#64677a)}
.orbit-calendar-polished .btn{min-height:36px;padding:7px 12px;border-radius:8px;white-space:normal}
.orbit-calendar-polished .cal-primary{background:#6851d6;color:white;border-color:#6851d6}
.orbit-calendar-polished .cal-connect{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin:12px 0}
.orbit-calendar-polished .cal-connect input{flex:1;min-width:120px}
.orbit-calendar-polished .cal-status{font-size:12px;padding:8px 10px;background:#7777770b;border-radius:8px}
.orbit-calendar-polished section{background:#77777705}
@media(max-width:600px){.orbit-calendar-polished{padding:16px!important;width:calc(100vw - 20px)!important;max-height:90dvh!important}.orbit-calendar-polished h2{font-size:18px}.orbit-calendar-polished .cal-connect>*{width:100%}.orbit-calendar-polished input[type=date]{max-width:100%}}
`;d.append(style);d.setAttribute("aria-label","Subsidiary Google Calendar");d.addEventListener("close",()=>{if(dialog===d)close()});
 const x=c.context(),header=el("div");header.style.cssText="display:flex;justify-content:space-between;align-items:center;gap:12px";
 const heading=el("div");heading.append(el("h2","Google Calendar"),el("p",x.name+" · Workspace integration"));header.append(heading,button("Close",close));d.append(header);
 d.append(el("p","Read-only Google appointments. Your existing Calendar integration remains available."));
 const status=el("p",initial);status.className="cal-status";status.setAttribute("role","status");d.append(status);
 const controls=el("div");controls.style.cssText="display:flex;flex-wrap:wrap;gap:8px;align-items:end";
 const dates=el("div");dates.style.cssText="display:flex;gap:8px;flex-wrap:wrap";
 const from=el("input"),to=el("input");from.type=to.type="date";from.value=x.date;to.value=x.date;
 for(const [i,label] of [[from,"From"],[to,"Through"]]){const l=el("label",label+" ");l.append(i);dates.append(l)}
 const events=el("div"),accounts=el("div");let busy=false;
 const report=e=>{if(dialog===d)status.textContent=e.message||String(e)};
 const run=async(fn)=>{if(busy||dialog!==d)return;busy=true;status.textContent="Working…";for(const n of d.querySelectorAll("button:not([data-keep])"))n.disabled=true;
  try{check(c);await fn();if(dialog===d&&status.textContent==="Working…")status.textContent="Ready."}catch(e){report(e)}finally{busy=false;if(dialog===d)for(const n of d.querySelectorAll("button"))n.disabled=false}};
 header.querySelector("button").dataset.keep="true";
 async function loadEvents(){
  if(!from.value||!to.value||from.value>to.value||Date.parse(to.value)-Date.parse(from.value)>365*86400000)throw Error("Choose a valid range of up to 366 days");
  events.replaceChildren(el("p","Loading appointments…"));
  try{
   const rows=await rpc(c,"orbit_calendar_events_v2",range(from.value,to.value));
   if(!Array.isArray(rows))throw Error("Invalid appointments response");
   const canAssign=["admin","lead","pm"].includes(x.persona)&&x.status==="active";const people=canAssign?await rpc(c,"orbit_calendar_assignment_people_v1"):[];if(dialog!==d)return;events.replaceChildren(el("h3",rows.length+" Google appointments"));
   for(const e of rows){const row=el("div");row.style.cssText="border-top:1px solid #e5e1ee;padding:9px 0;overflow-wrap:anywhere";
    row.append(el("strong",e.title||"Untitled appointment"),el("div",when(e)));
    if(e.location)row.append(el("div",e.location));if(e.internal_notes)row.append(el("p",e.internal_notes));
    if(e.google_url){try{const u=new URL(e.google_url);if(u.protocol==="https:"&&["calendar.google.com","www.google.com"].includes(u.hostname)){const a=el("a","Open in Google Calendar");a.href=u.href;a.target="_blank";a.rel="noopener noreferrer";row.append(a)}}catch{}}
    if(x.persona!=="observer"&&["admin","lead","pm"].includes(x.persona)&&x.status==="active"&&e.owner_slot==null){
     const owner=el("select"),customer=el("select"),notes=el("textarea");notes.maxLength=3000;notes.value=e.internal_notes||"";notes.rows=2;
     const empty=el("option","Unassigned");empty.value="";customer.append(empty);
     for(const item of c.context().customers||[]){const opt=el("option",item.name||item.id);opt.value=item.id;customer.append(opt)}
     if(e.customer_id&&![...customer.options].some(o=>o.value===e.customer_id)){const opt=el("option","Existing customer");opt.value=e.customer_id;customer.append(opt)}
     customer.value=e.customer_id||"";const none=el("option","Unassigned");none.value="";owner.append(none);for(const person of people){const opt=el("option",person.display_name);opt.value=person.people_id;owner.append(opt)}if(e.owner_people_id&&![...owner.options].some(o=>o.value===e.owner_people_id)){const opt=el("option","Previous assignee (no longer eligible)");opt.value=e.owner_people_id;opt.disabled=true;owner.append(opt)}owner.value=e.owner_people_id||"";
     for(const [name,input] of [["Assigned person",owner],["Customer",customer],["Internal notes",notes]]){const l=el("label",name+": ");l.style.cssText="display:block;margin-top:6px";input.style.maxWidth="100%";l.append(input);row.append(l)}
     row.append(button("Save ORBIT details",()=>run(async()=>{await rpc(c,"orbit_calendar_assignment_v2",{p_source:e.source_id,p_event:e.event_id,p_customer:customer.value||null,p_people:owner.value||null,p_notes:notes.value});await loadEvents();status.textContent="ORBIT details saved."})));
    }
    events.append(row);
   }
   if(!rows.length)events.append(el("p","No appointments for this period. Select a different date range."));
  }catch(e){events.replaceChildren();throw e}
 }
 async function loadAccounts(){
  if(c.context().persona!=="admin"){accounts.replaceChildren();return}
  accounts.replaceChildren(el("p","Loading connections…"));
  try{
   const list=await rpc(c,"orbit_calendar_connections_v1");if(!Array.isArray(list))throw Error("Invalid connection response");if(dialog!==d)return;
   accounts.replaceChildren(el("h3","Google accounts"));
   const label=el("input");label.maxLength=120;label.placeholder="Account label";label.setAttribute("aria-label","Account label");
   const connectRow=el("div");connectRow.className="cal-connect";const connectButton=button("Connect Google account",()=>run(()=>begin(c,label.value.trim()||"Google Calendar")));connectButton.classList.add("cal-primary");connectRow.append(label,connectButton);accounts.append(connectRow);
   for(const item of list){
    const card=el("section");card.style.cssText="border:1px solid #ddd8ea;border-radius:9px;padding:10px;margin-top:8px;overflow-wrap:anywhere";
    const stateLabel={legacy_unverified:"Verification required",connected:"Connected",disconnected:"Disconnected",not_configured:"Setup required"};card.append(el("strong",item.label),el("p",stateLabel[item.status]||"Status unavailable"));
    if(item.status==="connected"){
     card.append(button("Discover calendars",()=>run(async()=>{await edge(c,"orbit-google-calendar-discover",{connection:item.id});await loadAccounts()})));
     card.append(button("Disconnect locally",()=>{if(confirm("Disconnect this subsidiary only? Google account consent is retained; imported appointments are preserved."))run(async()=>{const r=await rpc(c,"orbit_calendar_disconnect_v1",{p_connection:item.id});if(r!==true)throw Error("Disconnection not confirmed");await loadAccounts()})}));
    }
    for(const s of item.sources||[]){
     const line=el("div");line.style.cssText="padding:8px 0;border-top:1px solid #e5e1ee;display:flex;flex-wrap:wrap;align-items:center;gap:6px";
     const source=el("div");source.style.cssText="flex:1;min-width:0;overflow-wrap:anywhere";const sourceName=s.display_name||s.summary||s.label||(s.calendar_id==="song.recruit@gmail.com"?"Song":s.calendar_id);source.append(el("strong",sourceName),el("p",({not_configured:"Setup required",synced:"Synced",success:"Synced",error:"Sync needs attention",pending:"Pending"})[s.sync_status]||"Sync status unavailable"));if(sourceName!==s.calendar_id){const detail=el("small",s.calendar_id);source.append(detail)}line.append(source);
     if(item.status==="connected"){
      line.append(button(s.sync_enabled?"Disable sync":"Enable sync",()=>run(async()=>{await rpc(c,"orbit_calendar_source_enable_v1",{p_source:s.id,p_enabled:!s.sync_enabled});await loadAccounts()})));
      if(s.sync_enabled)line.append(button("Sync now",()=>run(async()=>{await edge(c,"orbit-google-sync-universal",{source:s.id});await loadAccounts();await loadEvents();status.textContent="Sync request returned; check source status."})));
     }card.append(line);
    }accounts.append(card);
   }
   if(!list.length)accounts.append(el("p","No Google account connected for this subsidiary."));
  }catch(e){accounts.replaceChildren();throw e}
 }
 controls.append(dates,button("Refresh appointments",()=>run(loadEvents)));
 if(x.persona==="admin")controls.append(button("Refresh accounts",()=>run(loadAccounts)));
 d.append(accounts,el("h3","Calendar appointments"),controls,events);document.body.append(d);d.showModal();
 run(async()=>{const results=await Promise.allSettled([loadAccounts(),loadEvents()]);const errors=results.filter(r=>r.status==="rejected").map(r=>r.reason.message);status.textContent=[initial,...errors].filter(Boolean).join(" · ")||"Ready."});
}
window.ORBIT_CALENDAR_UNIVERSAL={connect,disconnect,open};
})();
