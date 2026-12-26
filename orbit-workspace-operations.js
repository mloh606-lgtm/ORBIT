/* In-tray and Recovery use the shared ORBIT shell and authenticated workspace context. */
(function(global){'use strict';
const endpoints={intray:'orbit_scoped_people_intray_v5',recovery:'orbit_recovery_list_v5'};
const actions={intray:['list','drop','route','retire'],recovery:['list','status','settings','checkpoint','export','preview','restore','prune','clear']};
function gateway(o){
 const sid=o.scope.subsidiary_id;
 const guard=()=>{if(!['active','legacy'].includes(o.scope.status)||!o.authorized())throw Error('Workspace access changed')};
 const verify=r=>{guard();if(r?.subsidiary_id!==sid)throw Error('Workspace mismatch');return r};
 return {async read(){guard();return verify(await o.read())},async call(panel,action,args={}){
  guard();if(!Object.hasOwn(endpoints,panel)||!actions[panel].includes(action))throw Error('Invalid workspace operation');
  const routes={list:'list',status:'status',settings:'settings',checkpoint:'checkpoint',export:'export',preview:'restore',restore:'restore',prune:'retention',clear:'retention'};
  if(panel==='intray'&&o.scope.status!=='active')throw Error('Workspace access changed');
  const params={...args,p_subsidiary:sid};
  if(panel==='intray'||['preview','restore','prune','clear'].includes(action))params.p_action=action;
  if(panel==='recovery'&&action==='preview')params.p_confirm=null;
  const {data,error}=await o.rpc(panel==='recovery'?'orbit_recovery_'+routes[action]+'_v5':endpoints[panel],params);guard();if(error)throw error;return verify(data)
 }};
}
let active=null;
function close(force=false){return active?active.close(force):true}
async function open(panel,o){
 if(!Object.hasOwn(endpoints,panel)||(!['active','legacy'].includes(o.scope.status)||(panel==='intray'&&o.scope.status!=='active'))||!o.authorized()||!close())return false;
 const name=panel==='intray'?'In-tray':'Recovery',g=gateway(o),dialog=document.createElement('dialog'),host=document.createElement('div');
 dialog.setAttribute('aria-label',name);dialog.style.cssText='width:min(850px,calc(100vw - 24px));max-height:calc(100dvh - 24px);padding:0;border:1px solid #d8dbe7;border-radius:12px;background:white;color:#252a40';
 dialog.append(host);const root=host.attachShadow({mode:'open'});if(panel==='recovery')dialog.style.width='min(980px,calc(100vw - 20px))';
 root.innerHTML='<style>:host{display:block;font:14px/1.5 Inter,system-ui,sans-serif;color:#252a40}*{box-sizing:border-box}main{padding:16px}header,.toolbar{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}header{border-bottom:1px solid #dfe1ea;padding-bottom:10px}h2,h3,p{margin:0}h2{font-size:18px}h3{font-size:15px}section{border:1px solid #dfe1ea;border-radius:10px;padding:12px;margin-top:12px;overflow-wrap:anywhere}.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px;margin:8px 0}label{display:block;font-weight:600}input,select,textarea,button{font:inherit;color:inherit;border:1px solid #cdd0dc;border-radius:8px;padding:8px;background:white;min-height:44px;max-width:100%}input,select,textarea{width:100%;min-width:0}textarea{min-height:64px}button{cursor:pointer;font-weight:600}button.primary{background:#6755d5;color:white;border-color:#6755d5}button:disabled{opacity:.5;cursor:default}button:focus-visible,input:focus-visible,select:focus-visible,textarea:focus-visible{outline:3px solid #9b8df3;outline-offset:2px}#status{color:#596174;min-height:24px;margin-top:8px}small{color:#596174}@media(max-width:480px){main{padding:12px}.grid{grid-template-columns:1fr}.toolbar{justify-content:flex-start}}</style><main><header><h2 id="title"></h2><button id="close">Close</button></header><p id="status" role="status" aria-live="polite"></p><div id="body"></div></main>';
 const $=id=>root.getElementById(id),body=$('body'),msg=s=>$('status').textContent=s;if(panel==='recovery'){const style=document.createElement('style');style.textContent='main{padding:12px 16px}#status{min-height:0;margin:6px 0}#body section{margin-top:8px;padding:10px}#body .recovery-settings .grid{grid-template-columns:repeat(3,minmax(0,1fr));gap:8px}.recovery-history .toolbar{justify-content:flex-end}.recovery-register{margin-top:8px;border:1px solid #e2e5ef;border-radius:8px;overflow:hidden}.recovery-register-header,.recovery-row{display:grid;grid-template-columns:minmax(110px,1fr) minmax(140px,1.2fr) auto;align-items:center;gap:8px;padding:8px 10px}.recovery-register-header{font-weight:700;font-size:11px;color:#596174;background:#f4f5fa}.recovery-row{border-top:1px solid #e4e6ef}.recovery-row h3{font-size:13px;overflow-wrap:anywhere}.recovery-row .toolbar{gap:5px;justify-content:flex-end}.recovery-preview{grid-column:1/-1;background:#f8f7ff;border-radius:7px;padding:9px}.recovery-preview:empty{display:none}button,input,select{min-height:34px;font-size:12px;padding:6px 9px}.recovery-row small{font-size:11px}@media(max-width:600px){#body .recovery-settings .grid{grid-template-columns:1fr}.recovery-register-header{display:none}.recovery-row{grid-template-columns:1fr auto}.recovery-row .toolbar{grid-column:1/-1;justify-content:flex-start}.recovery-row button{min-height:42px}.recovery-history button{min-height:40px}}';root.append(style)}
 let busy=false,dead=false,ctx=null,model=null;
 const controller={close(force=false){if(busy&&!force)return false;dead=true;dialog.close();dialog.remove();if(active===controller)active=null;return true}};
 active=controller;$('title').textContent=o.scope.name+' · '+name;$('close').onclick=()=>controller.close();dialog.addEventListener('cancel',e=>{e.preventDefault();controller.close()});document.body.append(dialog);dialog.showModal();
 function el(tag,value,where=body){const x=document.createElement(tag);if(value!=null)x.textContent=value;where.append(x);return x}
 function section(title){const s=el('section');el('h3',title,s);return s}
 function button(label,where,fn,primary=false){const b=el('button',label,where);b.type='button';if(primary)b.className='primary';b.onclick=fn;return b}
 function grid(where){const d=el('div',null,where);d.className='grid';return d}
 function field(where,label,type,value='',items=null){const wrap=el('label',label,where),x=el(items?'select':type==='textarea'?'textarea':'input',null,wrap);if(items){for(const [v,t] of items){const op=el('option',t,x);op.value=v}}else if(type!=='textarea')x.type=type;x.value=value||'';return x}
 const lock=on=>{busy=on;for(const b of root.querySelectorAll('button,input,select,textarea'))b.disabled=on};
 async function reload(){ctx=await g.read();model=await g.call(panel,'list');if(dead)return;body.replaceChildren();panel==='intray'?renderTray():renderRecovery();}
 async function run(fn,mutate=false){if(busy||dead)return;lock(true);msg('Working…');try{await fn();if(dead)return;if(mutate){await o.refresh();await reload()}msg('Ready.')}catch(e){if(!dead)msg(e.code==='40001'?'Workspace changed. Close and reopen to refresh.':e.code==='PGRST202'?'This register is awaiting database migration. No changes made.':'Operation unavailable or rejected. Check access, details and current revision.')}finally{if(!dead)lock(false)}}
 function renderTray(){
  if(!Array.isArray(model.records))throw Error('Invalid register');
  if(model.can_drop===true){const s=section('New executive request'),d=grid(s),title=field(d,'Request','text'),desc=field(d,'Description','textarea'),start=field(d,'Start date','date'),due=field(d,'Due date','date');let request=crypto.randomUUID();button('Add to In-tray',s,()=>run(()=>g.call(panel,'drop',{p_id:request,p_fields:{title:title.value,description:desc.value,start_date:start.value,due_date:due.value}}),true),true)}
  if(!model.records.length)el('p','No requests yet.');
  for(const r of model.records){const s=section(r.title);const act=ctx.payload.activities.find(a=>a.id===r.activity_id);el('small',[r.status,act?.status,r.start_date,r.due_date].filter(Boolean).join(' · '),s);el('p',r.description||'',s);if(r.retirement_reason)el('p',r.retirement_reason,s);
   if(r.status!=='In-tray'||model.can_route!==true)continue;
   const d=grid(s),members=(ctx.roster||[]).filter(m=>m.role!=='observer'&&m.active!==false&&m.people_id).map(m=>[m.people_id,m.display_name]),lead=field(d,'Lead','select','',[['','Select lead'],...members]),co=field(d,'Co-lead','select','',[['','None'],...members]),customer=field(d,'Customer','select','',[['','None'],...(ctx.payload.customers||[]).map(m=>[m.id,m.name||m.title||m.id])]),project=field(d,'Project','select','',[['','None'],...(ctx.payload.projects||[]).filter(p=>!['Done','Archived','Cancelled'].includes(p.status)).map(p=>[p.id,p.title])]),start=field(d,'Start date','date',r.start_date),due=field(d,'Due date','date',r.due_date),notes=field(d,'Routing notes','textarea'),reason=field(d,'Retirement reason (20+ characters)','textarea');
   const bar=el('div',null,s);bar.className='toolbar';
   const common={p_id:r.id,p_version:r.version,p_revision:ctx.revision};
   button('Organise into activity',bar,()=>run(()=>g.call(panel,'route',{...common,p_fields:{lead:lead.value,co_lead:co.value,customer:customer.value,project:project.value,start_date:start.value,due_date:due.value,notes:notes.value}}),true),true);
   button('Retire request',bar,()=>{if(confirm('Retire this request without creating an activity?'))run(()=>g.call(panel,'retire',{...common,p_fields:{reason:reason.value}}),true)});
  }
 }
 function renderRecovery(){
  if(!Array.isArray(model.snapshots)||!Number.isSafeInteger(Number(model.current_revision)))throw Error('Invalid recovery response');
  const rev=Number(model.current_revision),s=section('Current revision '+rev);el('p','Protect a checkpoint before corrective changes. Recovery does not overwrite appointments, lifecycle history, or other protected registers.',s);
  const settings=section('Recovery settings'),sg=grid(settings);settings.className='recovery-settings';
  const enabled=field(sg,'Automatic snapshots','select',model.enabled?'true':'false',[['true','Enabled'],['false','Paused']]);
  const count=field(sg,'Maximum ordinary snapshots','select',String(model.max_revisions),[10,25,50,100].map(n=>[String(n),String(n)]));
  const periods=[7,30,90].map(n=>[String(n),n+' days']);if(o.scope.status!=='legacy')periods.unshift(['none','No age limit']);
  const days=field(sg,'Retention period','select',model.max_days==null?'none':String(model.max_days),periods);
  el('small','Protected checkpoints are retained separately. Pausing snapshots does not delete history.',settings);
  button('Save recovery settings',settings,()=>{if(enabled.value==='false'&&model.enabled&&!confirm('Pause new snapshots? Existing history remains.'))return;run(()=>g.call(panel,'settings',{p_enabled:enabled.value==='true',p_count:Number(count.value),p_days:days.value==='none'?null:Number(days.value)}),true)},true);
  button('Protect current checkpoint',s,()=>{if(confirm('Protect current revision '+rev+'?'))run(()=>g.call(panel,'checkpoint',{p_expected:rev,p_confirm:'PROTECT CURRENT'}),true)},true);
  const history=section('Recovery history'),tools=el('div',null,history);history.className='recovery-history';tools.className='toolbar';
  el('small',model.snapshots.length+' snapshots · '+model.snapshots.filter(x=>x.protected).length+' protected',history);
  async function downloadHistory(){const result=await g.call(panel,'export',{p_revision:null});if(dead)return;const url=URL.createObjectURL(new Blob([JSON.stringify(result,null,2)],{type:'application/json'})),a=document.createElement('a');a.href=url;a.download='orbit-'+o.scope.subsidiary_id+'-recovery.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}
  button('Export full history',tools,()=>run(downloadHistory));
  for(const [action,label] of [['prune','Prune expired history'],['clear','Clear ordinary history']])button(label,tools,()=>run(async()=>{await downloadHistory();if(dead)return;if(prompt('Verify the export is saved securely. Protected checkpoints remain. Type DELETE HISTORY to continue.')!=='DELETE HISTORY')return;await g.call(panel,action,{p_expected:rev,p_confirm:'DELETE HISTORY'});await o.refresh();await reload()}));
  if(!model.snapshots.length)el('p','No saved checkpoints yet.',history);
  const register=el('div',null,history);register.className='recovery-register';if(model.snapshots.length){const heading=el('div',null,register);heading.className='recovery-register-header';for(const label of ['Revision / protection','Saved / activities','Actions'])el('span',label,heading)}
  for(const r of model.snapshots){const item=el('div',null,register);item.className='recovery-row';el('h3','Revision '+r.revision+(r.protected?' · Protected':''),item);el('small',String(r.saved_at)+' · '+r.activities+' activities',item);const bar=el('div',null,item);bar.className='toolbar';
   button('Export snapshot',bar,()=>run(async()=>{const result=await g.call(panel,'export',{p_revision:r.revision});if(dead)return;const url=URL.createObjectURL(new Blob([JSON.stringify(result,null,2)],{type:'application/json'})),a=document.createElement('a');a.href=url;a.download='orbit-'+o.scope.subsidiary_id+'-revision-'+r.revision+'.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}));
   if(Number(r.revision)===rev)continue;
   const preview=el('div',null,item);preview.className='recovery-preview';
   button('Preview restore',bar,()=>run(async()=>{const p=await g.call(panel,'preview',{p_revision:r.revision,p_expected:rev});if(dead)return;preview.replaceChildren();el('h3','Restoration preview',preview);el('p','Revision '+p.current_revision+' → '+p.target_revision,preview);for(const [label,before,after] of [['Activities',p.activities_before,p.activities_after],['Customers',p.customers_before,p.customers_after],['Notes',p.notes_before,p.notes_after]])el('p',label+': '+before+' → '+after,preview);el('small','Preview passed. Restore rechecks permissions, editing leases, relationships and revision. Current revision will be protected.',preview);button('Restore this revision',preview,()=>run(async()=>{if(prompt('Close other editing sessions. Type RESTORE '+r.revision+' to confirm.')!=='RESTORE '+r.revision)return;await g.call(panel,'restore',{p_revision:r.revision,p_expected:rev,p_confirm:'RESTORE '+r.revision});await o.refresh();await reload()}),true)}));
  }
 }
 await run(reload);return true;
}
global.ORBIT_WORKSPACE_OPERATIONS=Object.freeze({open,close,gateway});
})(window);
