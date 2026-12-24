(()=>{'use strict';
const $=id=>document.getElementById(id), params=new URLSearchParams(location.search), sid=params.get('subsidiary'), legacy='e572a86b-aba4-422f-b404-2d28f30eb324', roles={member:'Team Member',observer:'Observer',lead:'Team Lead',pm:'Project Manager',admin:'Administrator'};
let client,model=null,editing=null,busy=false,userId,epoch=0;
const cfg=window.ORBIT_CONFIG||{}, url=new URL('https://orbit.mloh606.workers.dev/index.html');
if(sid&&sid!==legacy)url.searchParams.set('subsidiary',sid);$('back').href=url.href;
const status=(msg,isError=false)=>{$('status').textContent=msg;$('status').classList.toggle('error',isError)};
const button=(label,fn,cls='')=>{const b=document.createElement('button');b.type='button';b.textContent=label;b.className=cls;b.onclick=fn;return b};
const rpc=async(action,details={})=>{const r=await client.rpc('orbit_team_admin_v1',{p_subsidiary:sid,p_action:action,p_details:details});if(r.error)throw Error(r.error.message);return r.data};
function render(){
 if(!model)return;const list=model.members||[];$('title').textContent=model.name+' · Team';
 $('scopeNote').textContent='Membership and personas apply only to '+model.name+'. Assigned Authority is managed separately.';
 $('governance').hidden=!model.super_admin;$('legacySettings').hidden=model.status!=='legacy';$('count').textContent='· '+list.filter(m=>m.active).length+' active';
 const rows=$('rows');rows.replaceChildren();
 for(const m of list.filter(m=>$('filter').value==='all'||m.active||(!m.verified&&!m.removed))){
 const tr=rows.insertRow();let c=tr.insertCell(),strong=document.createElement('strong'),small=document.createElement('small');strong.textContent=m.display_name;small.textContent=m.email;c.append(strong,small);if(m.member_slot){const slot=document.createElement('small');slot.textContent='Slot '+m.member_slot;c.append(slot)}
 c=tr.insertCell();c.dataset.label='Persona';c.textContent=roles[m.persona]||m.persona;
 c=tr.insertCell();c.dataset.label='Status';const p=document.createElement('span');p.className='pill '+(m.active&&m.verified?'active':!m.verified&&!m.removed?'pending':'');p.textContent=m.removed?'Removed':!m.verified?'Pending sign-in':m.active?'Active':'Suspended';c.append(p);
 c=tr.insertCell();c.append(button(m.protected?'Details':'Manage',()=>open(m)));
 }
 if(!rows.rows.length){const c=rows.insertRow().insertCell();c.colSpan=4;c.textContent='No members to display.'}
 $('content').hidden=false;
}
async function load(){const n=++epoch;const r=await rpc('list');if(n!==epoch)return false;if(!r||r.id!==sid||!Array.isArray(r.members))throw Error('Invalid workspace response');model=r;render();return true}
function inviteText(m){return 'You have been invited to '+model.name+' on ORBIT. Sign in at '+url.href+' using '+m.email+'. Choose Email sign-in link to verify your account. If access is pending, contact your workspace administrator after verification.'}
async function copyInvite(m){try{await navigator.clipboard.writeText(inviteText(m));$('dialogStatus').textContent='Invitation copied.'}catch{prompt('Copy invitation',inviteText(m))}}
function open(m=null){if(busy)return;editing=m;$('editorTitle').textContent=m?m.display_name:'Add member';$('editorNote').textContent=m?(m.protected?'This account is protected. Membership changes are unavailable here.':m.email+' · '+model.name):'Access will apply only to '+model.name+'. An existing verified login can be reused.';$('dialogStatus').textContent='';$('newFields').hidden=!!m;$('email').required=!m;$('display').required=!m;
 $('email').value='';$('display').value='';$('persona').replaceChildren();for(const [k,v] of Object.entries(roles))if(k!=='admin'||model.super_admin||m?.persona==='admin')$('persona').append(new Option(v,k));$('persona').value=m?.persona||'member';
 $('personaLabel').hidden=!!m?.protected;$('save').hidden=!!m?.protected;$('save').textContent=m?'Save persona':'Add member';$('save').disabled=!!m;$('persona').onchange=()=>{$('save').disabled=!!m&&$('persona').value===m.persona};
 const actions=$('memberActions');actions.replaceChildren();if(m){actions.append(button('Copy invitation',()=>copyInvite(m)),button('Compose invitation email',()=>{location.href='mailto:'+encodeURIComponent(m.email)+'?subject='+encodeURIComponent('ORBIT invitation · '+model.name)+'&body='+encodeURIComponent(inviteText(m))}));if(m.active){actions.append(button('Send recovery email',async()=>{if(!confirm('Send password recovery email to '+m.email+'?'))return;const r=await client.auth.resetPasswordForEmail(m.email,{redirectTo:'https://orbit.mloh606.workers.dev/reset-password.html'});$('dialogStatus').textContent=r.error?r.error.message:'Recovery requested.'}))}
 if(!m.protected){actions.append(button(m.active?'Suspend':'Reinstate',()=>mutate(m.active?'suspend':'reinstate',m)),button('Remove',()=>mutate('remove',m),'danger'))}}
 $('editor').showModal();
}
async function mutate(action,m,extra={}){if(busy)return;const details=m?{email:m.email,expected_active:m.active,expected_persona:m.persona,expected_authority:m.executive_role,...extra}:extra;
 if(['suspend','remove','reinstate'].includes(action)&&!confirm((action==='remove'?'Remove access and assigned authority':action==='suspend'?'Suspend access':'Reinstate access')+' for '+m.display_name+' in '+model.name+' only? Historical records are retained.'))return;
 busy=true;$('editor').querySelectorAll('button,input,select').forEach(e=>e.disabled=true);let saved=false;try{await rpc(action,details);saved=true;$('editor').close();status('Saved to '+model.name+'.');await load()}catch(e){if(saved){model=null;$('content').hidden=true;status('Saved, but refresh failed. Reload before making another change.',true)}else $('dialogStatus').textContent=e.message}finally{busy=false;$('editor').querySelectorAll('button,input,select').forEach(e=>e.disabled=false)}}
 $('form').onsubmit=e=>{e.preventDefault();if(editing)mutate('persona',editing,{persona:$('persona').value});else mutate('add',null,{email:$('email').value.trim(),display_name:$('display').value.trim(),persona:$('persona').value})};
 $('close').onclick=()=>$('editor').close();$('add').onclick=()=>open();$('filter').onchange=render;$('refresh').onclick=async()=>{if(busy)return;busy=true;try{await load();status('Up to date.')}catch(e){model=null;$('content').hidden=true;status(e.message,true)}finally{busy=false}};
 async function boot(){if(!sid||!/^[0-9a-f-]{36}$/i.test(sid))throw Error('Open Team from the intended workspace. No workspace was selected.');if(!cfg.url||!cfg.publishableKey||!window.supabase)throw Error('Unable to connect to ORBIT.');client=window.supabase.createClient(cfg.url,cfg.publishableKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});const r=await client.auth.getUser();if(r.error||!r.data?.user?.id)throw Error('Sign in to ORBIT first.');userId=r.data.user.id;client.auth.onAuthStateChange((event,session)=>{if(event==='SIGNED_OUT'||(session?.user?.id&&session.user.id!==userId)){epoch++;model=null;$('content').hidden=true;$('editor').close();status('Session changed. Sign in again.',true)}});await load();status('Up to date.')}
 boot().catch(e=>status(e.message,true));
})();