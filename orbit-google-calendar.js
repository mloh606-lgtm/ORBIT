/* ORBIT Calendar Google importer: additive DOM integration.
   Only the Supabase Edge Function can pull from Google Apps Script.
   No Google credentials or imported data are written into ORBIT workspace JSON. */
(()=>{"use strict";
let client=null,isAdmin=()=>false,customers=()=>[],meetings=[],projects=[],loaded=false,busy=false,lastSync="";
let observer=null,refreshing=null,scheduled=false,statusText="";
const TZ="Asia/Kuala_Lumpur";
const JEV="classroom104186361625852751460@group.calendar.google.com";
const sourceName=r=>r.calendar_id===JEV?"JEV Talent Development":"Song Recruit";
const sourceColor=r=>r.calendar_id===JEV?"#c35b00":"#16825b";
const sourceBg=r=>r.calendar_id===JEV?"#fff2e5":"#e7f7ef";
const esc=(s)=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const dayFmt=new Intl.DateTimeFormat("en-CA",{timeZone:TZ,year:"numeric",month:"2-digit",day:"2-digit"});
const timeFmt=new Intl.DateTimeFormat("en-GB",{timeZone:TZ,hour:"2-digit",minute:"2-digit",hour12:false});
const dateOf=(s)=>dayFmt.format(new Date(s)).split("/").reverse().join("-"); // below uses formatToParts for cross-browser consistency
function dateKey(s){const p=dayFmt.formatToParts(new Date(s));return ["year","month","day"].map(k=>p.find(x=>x.type===k)?.value).join("-")}
const timeOf=(s)=>timeFmt.format(new Date(s));
const minute=60000;
const warn=(message)=>{statusText=message;const el=document.getElementById("og-status");if(el)el.textContent=message;else console.warn("Google calendar",message)};
const msg=(message)=>{warn(message);};
function available(){return Boolean(client)}
function visibleDays(){
 const grid=document.querySelector("#main[data-orbit-view='calendar'] .calendar-grid");
 if(!grid)return [];
 return [...grid.querySelectorAll(".day[data-date]")].map(el=>({date:el.dataset.date,el}));
}
function eventsOnDay(day){
 const start=new Date(day+"T00:00:00+08:00").getTime();
 const end=start+86400000;
 return meetings.filter(r=>new Date(r.start_at).getTime()<end&&new Date(r.end_at).getTime()>start);
}
function addEventToDay(el,rows){
 const marker=document.createElement("div");marker.className="og-calendar-events";marker.style.cssText="display:grid;gap:3px;margin-top:3px;min-width:0";
 for(const r of rows){
  const b=document.createElement("button");b.type="button";b.className="og-event event-pill";
  b.dataset.googleId=r.id;
  // Match native ORBIT calendar pills. Source colour belongs to the dot, not a box border.
  b.style.cssText="display:flex;align-items:center;gap:5px;width:100%;min-width:0;padding:4px 5px;margin:0;border:0;border-radius:5px;background:rgba(225,225,238,.5);color:#4f5268;font-family:inherit;font-size:10px;font-weight:650;line-height:normal;text-align:left;cursor:pointer";
  b.setAttribute("aria-label",sourceName(r)+" · "+(r.all_day?"All day":timeOf(r.start_at))+" · "+r.title);
  const dot=document.createElement("span");dot.className="dot";dot.style.cssText="display:inline-block;flex:none;width:7px;height:7px;border-radius:50%;background:"+sourceColor(r);
  const label=document.createElement("span");label.textContent=r.title;label.style.cssText="display:block;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap";
  b.append(dot,label);
  marker.append(b);
 }
 el.append(marker);
}
function renderOverlay(){
 const main=document.querySelector("#main[data-orbit-view='calendar']");
 if(!main)return;
 const tools=main.querySelector(".calendar-tools");
 if(tools&&!tools.querySelector("#og-controls")){
  const block=document.createElement("div");block.id="og-controls";block.style.cssText="display:flex;align-items:center;gap:7px;flex-wrap:wrap";
  block.innerHTML='<span style="color:#16825b;font-weight:700;font-size:11px">● Song</span> <span style="color:#c35b00;font-weight:700;font-size:11px">● JEV Talent</span>'+
   (isAdmin()?'<button type="button" class="btn mini primary" id="og-sync">↻ Sync Now</button>':'')+
   '<button type="button" class="btn mini" id="og-reload">Refresh</button>'+
   '<span id="og-status" style="font-size:10px;color:#747b8e"></span>';
  tools.prepend(block);
  const syncButton=block.querySelector("#og-sync");if(syncButton&&busy){syncButton.disabled=true;syncButton.textContent="Syncing…";}
  warn(statusText||lastSync|| (loaded?(meetings.length+" Google events imported"):"Loading Google calendar…"));
 }
 const all=visibleDays();
 for(const {date,el} of all){
  if(el.querySelector(".og-calendar-events"))continue;
  const rows=eventsOnDay(date);
  if(rows.length) addEventToDay(el,rows);
 }
 const agenda=main.querySelector(".side-section .side-date")?.closest(".side-section");
 const selected=main.querySelector(".day.selected")?.dataset.date;
 if(agenda&&selected&&!agenda.querySelector(".og-agenda")){
  const rows=eventsOnDay(selected);
  if(rows.length){
   const list=document.createElement("div");list.className="og-agenda";list.style.cssText="border-top:1px solid #d8e8dd;margin-top:12px;padding-top:10px";
   list.innerHTML='<b style="font-size:12px;color:#16825b">Google appointments</b>';
   for(const r of rows){
    const b=document.createElement("button");b.type="button";b.className="og-event";b.dataset.googleId=r.id;
    b.style.cssText="display:block;width:100%;margin-top:8px;padding:9px 11px;text-align:left;background:"+sourceBg(r)+";border:1px solid "+sourceColor(r)+";border-radius:9px;color:"+sourceColor(r)+";font-size:12px;cursor:pointer";
    b.textContent=sourceName(r)+" · "+(r.all_day?"All day":timeOf(r.start_at))+" · "+r.title+
      (r.project_id?" · "+(projects.find(p=>p.id===r.project_id)?.name||"Assigned project"):r.customer_id?" · "+(customers().find(c=>c.id===r.customer_id)?.name||"Assigned customer/project"):"");
    list.append(b);
   }
   agenda.append(list);
  }
 }
}
function schedule(){
 if(scheduled)return;scheduled=true;
 queueMicrotask(()=>{scheduled=false;renderOverlay()});
}
function openModal(row){
 if(!row)return;
 document.getElementById("og-modal")?.remove();
 const wrap=document.createElement("div");wrap.id="og-modal";
 wrap.style.cssText="position:fixed;inset:0;z-index:100001;background:#0e153097;display:flex;align-items:center;justify-content:center;padding:16px";
 const sheet=document.createElement("div");sheet.style.cssText="width:min(540px,100%);max-height:90vh;overflow:auto;background:#fff;border-radius:17px;padding:24px;color:#273049;box-shadow:0 20px 70px #0003";
 const d=new Intl.DateTimeFormat("en-MY",{timeZone:TZ,dateStyle:"medium",timeStyle:"short"});
 const proj=projects.map(p=>'<option value="p:'+esc(p.id)+'" '+(row.project_id===p.id?'selected':'')+'>'+esc(p.name)+'</option>').join("")+
 customers().map(c=>'<option value="c:'+esc(c.id)+'" '+(row.customer_id===c.id?'selected':'')+'>'+esc(c.name)+' (ORBIT customer/project)</option>').join("");
 let owners='<option value="">Not assigned</option>';
 // Existing member slots 1 to 5, with labels supplied by current ORBIT UI where available.
 const team=document.querySelector("#activeMember");
 for(let i=1;i<=5;i++){const label=team?.querySelector('option[value="m'+i+'"]')?.textContent||"Team member "+i;owners+='<option value="'+i+'" '+(row.owner_slot===i?'selected':'')+'>'+esc(label)+'</option>';}
 sheet.innerHTML='<div style="display:flex;justify-content:space-between;align-items:start;gap:12px"><div>'+
  '<div style="color:#159361;font-size:12px;font-weight:800">GOOGLE CALENDAR · '+esc(sourceName(row))+'</div>'+
  '<h2 style="margin:6px 0 12px;font-size:21px">'+esc(row.title)+'</h2></div>'+
  '<button type="button" id="og-close" aria-label="Close" style="font-size:24px;background:none;border:0;cursor:pointer">×</button></div>'+
  '<p style="font-size:13px;color:#687087">'+esc(d.format(new Date(row.start_at)))+' – '+esc(d.format(new Date(row.end_at)))+'</p>'+
  (row.location?'<p style="font-size:12px">'+esc(row.location)+'</p>':'')+
  '<p style="font-size:12px;color:#707589">Meeting title and time are controlled by Google. ORBIT project and internal notes remain independent.</p>'+
  '<form id="og-form" style="display:grid;gap:12px">'+
  '<label style="display:grid;gap:5px;font-size:12px;font-weight:700">Assign to ORBIT project<select name="project" style="width:100%;padding:11px;border:1px solid #d8dce8;border-radius:9px"><option value="">Unassigned / General calendar</option>'+proj+'</select></label>'+
  (!projects.length?'<p style="font-size:11px;color:#a66c2a">No ORBIT project records are available yet. Create a project first to assign this meeting.</p>':'')+
  '<label style="display:grid;gap:5px;font-size:12px;font-weight:700">Internal person responsible<select name="owner" style="width:100%;padding:11px;border:1px solid #d8dce8;border-radius:9px">'+owners+'</select></label>'+
  '<label style="display:grid;gap:5px;font-size:12px;font-weight:700">Internal notes / follow-up<textarea name="notes" maxlength="3000" rows="3" style="width:100%;padding:11px;border:1px solid #d8dce8;border-radius:9px">'+esc(row.internal_notes)+'</textarea></label>'+
  '<div style="display:flex;justify-content:space-between;gap:10px;align-items:center;flex-wrap:wrap">'+
  (row.google_url?'<a target="_blank" rel="noopener noreferrer" href="'+esc(row.google_url)+'" style="font-size:12px">Open original meeting ↗</a>':'<span></span>')+
  '<button type="submit" style="background:#6955d9;color:#fff;border:0;border-radius:9px;padding:11px 18px;cursor:pointer">Save in ORBIT</button></div></form>';
 wrap.append(sheet);document.body.append(wrap);
 wrap.querySelector("#og-close").addEventListener("click",()=>wrap.remove());
 wrap.addEventListener("click",e=>{if(e.target===wrap)wrap.remove()});
 wrap.querySelector("#og-form").addEventListener("submit",async e=>{
  e.preventDefault();const form=e.currentTarget,button=form.querySelector('[type="submit"]');
  if(!available())return msg("Sign in to assign a meeting");
  button.disabled=true;button.textContent="Saving…";
  const value=form.elements.project.value;const p=value.startsWith("p:")?value.slice(2):null;
  const c=value.startsWith("c:")?value.slice(2):null;
  const o=Number(form.elements.owner.value)||null,n=form.elements.notes.value.slice(0,3000);
  const {data,error}=await client.from("orbit_google_events").update({project_id:p,customer_id:c,owner_slot:o,internal_notes:n}).eq("id",row.id).select("id").single();
  if(error||!data){button.disabled=false;button.textContent="Save in ORBIT";return alert("Assignment could not be saved: "+(error?.message||"No permission"));}
  Object.assign(row,{project_id:p,customer_id:c,owner_slot:o,internal_notes:n});wrap.remove();document.querySelectorAll("#main .og-agenda").forEach(el=>el.remove());renderOverlay();
 });
}
async function load(){
 if(!available())return false;
 if(refreshing)return refreshing;
 const source=client;
 const page=async(build)=>{const rows=[];for(let offset=0;offset<100000;offset+=500){const {data,error}=await build().range(offset,offset+499);if(error)throw Error(error.message);rows.push(...(data||[]));if(!data||data.length<500)return rows;}throw Error("Calendar pagination safety limit reached");};
 refreshing=(async()=>{try{
  const [ev,pr]=await Promise.all([
   page(()=>source.from("orbit_google_events").select("id,calendar_id,title,start_at,end_at,all_day,location,google_url,project_id,customer_id,owner_slot,internal_notes").eq("active",true).order("start_at").order("id")),
   page(()=>source.rpc("orbit_project_directory").order("name").order("id")).catch(()=>null)
  ]);
  if(source!==client)return false;
  meetings=ev; if(pr!==null)projects=pr;loaded=true;
  document.querySelectorAll("#main .og-calendar-events,#main .og-agenda").forEach(el=>el.remove());
  warn(meetings.length+" imported Google meetings"+(lastSync?" · "+lastSync:""));
  renderOverlay();return true;
 }catch(err){warn("Calendar refresh failed; previous events retained: "+err.message);return false}
 })();try{return await refreshing}finally{refreshing=null}
}
function syncErrorDetail(detail){
 const message=String(detail||"Unknown sync error");
 if(/failed to send a request to the edge function|failed to fetch|networkerror|connection failed|load failed/i.test(message))return "Connection to calendar sync unavailable. Check your connection, then retry.";
 if(/invalid session|sign in required|invalid jwt|missing authorization|jwt expired/i.test(message))return "Session expired. Sign in again and retry.";
 return message;
}
function summarizeSyncFailures(failures){
 const groups=new Map();
 for(const {stage,detail} of failures){if(!groups.has(detail))groups.set(detail,[]);groups.get(detail).push(stage)}
 return [...groups].map(([detail,stages])=>stages.length===6?"All 6 stages failed: "+detail:stages.join(", ")+": "+detail).join(" · ");
}
async function sync(){
 if(busy||!available())return;
 if(!isAdmin())return msg("Only ORBIT administrators can use Sync Now");
 busy=true;const button=document.getElementById("og-sync");if(button){button.disabled=true;button.textContent="Syncing…"}
 try{
  let imported=0,removed=0,completed=0;const failures=[];
  const stages=["Song · recent","Song · 3–9 months","Song · 9–12 months","JEV Talent · recent","JEV Talent · 3–9 months","JEV Talent · 9–12 months"];
  for(let stage=0;stage<stages.length;stage++){
   warn("Syncing "+(stage+1)+"/"+stages.length+" · "+stages[stage]+"…");
   const current=document.getElementById("og-sync");if(current){current.disabled=true;current.textContent="Sync "+(stage+1)+"/"+stages.length;}
   let data,error;try{({data,error}=await client.functions.invoke("orbit-google-sync",{body:{stage}}));}catch(err){failures.push({stage:stages[stage],detail:syncErrorDetail(err.message||"Connection failed")});continue;}
   if(error||!data?.ok){
    let detail=data?.error||error?.message||"Unknown sync error";
    if(error?.context?.json){try{const response=await error.context.json();detail=response.error||detail}catch(_){}}
    failures.push({stage:stages[stage],detail:syncErrorDetail(detail)});continue;
   }
   imported+=Number(data.imported||0);removed+=Number(data.removed||0);completed++;
  }
  if(completed===6)lastSync="Last complete sync "+new Date().toLocaleString("en-MY",{timeZone:TZ});
  const refreshed=await load();warn((completed===0?"Sync unsuccessful — existing appointments retained.":imported+" meetings received across "+completed+"/6 stages; "+removed+" cancellations")+" · "+(lastSync||"No complete sync this session")+(failures.length?" · "+summarizeSyncFailures(failures):"")+(refreshed?"":" · Display refresh failed"));
 }catch(err){warn("Sync unsuccessful: "+err.message)}
 finally{busy=false;const current=document.getElementById("og-sync");if(current){current.disabled=false;current.textContent="↻ Sync Now"}}
}
document.addEventListener("click",e=>{
 const button=e.target.closest?.(".og-event,#og-sync,#og-reload");
 if(!button)return;
 e.preventDefault();e.stopPropagation();e.stopImmediatePropagation();
 if(button.id==="og-sync")sync();
 else if(button.id==="og-reload")load();
 else openModal(meetings.find(r=>r.id===button.dataset.googleId));
},true);
window.ORBIT_GOOGLE={
 connect(c,admin,customerProvider){client=c;isAdmin=admin;customers=customerProvider||(()=>[]);load();if(!observer){
   const root=document.getElementById("main");
   if(root){observer=new MutationObserver(schedule);observer.observe(root,{childList:true,subtree:false})}
 }}
};
})();
