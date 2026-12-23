// Local fixture only. Run: node scripts/test-phase2h-admin-browser.cjs
// Install Playwright and its Chromium locally or set CHROMIUM_PATH.
// The application HTML/CSS/JS are unmodified and all network requests are blocked.
'use strict';
const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),{pathToFileURL}=require('node:url');
const fixture=String.raw`
const subsidiaries=[{id:'legacy',name:'NexPipo',status:'legacy'},{id:'ops',name:'PipoNex Ops',status:'draft'},{id:'jev',name:'JEV',status:'draft'},{id:'active',name:'QA Active',status:'active'}];
let memberships=[{subsidiary_id:'ops',email:'long.fixture.executive@example.invalid',display_name:'Sample Executive With Long Name',persona:'admin',executive_role:'coo',active:true}];
let activeRole='coo', canManage=true, drafts={}, calls=[];
window.qa={calls,revoke:()=>{canManage=false}};
function rows(){return [{subsidiary_id:'legacy',subsidiary_name:'NexPipo',workspace_status:'legacy',email:'legacy@example.invalid',display_name:'Protected CEO',persona:'admin',executive_role:'ceo',active:true,editable:false,foreward_access:true},{subsidiary_id:'active',subsidiary_name:'QA Active',workspace_status:'active',email:'qa.exec@example.invalid',display_name:'Fixture COO',persona:'admin',executive_role:activeRole,active:true,editable:true,foreward_access:activeRole!=='none'},...memberships.map(m=>({...m,subsidiary_name:subsidiaries.find(s=>s.id===m.subsidiary_id).name,workspace_status:'draft',executive_role:m.executive_role||'none',foreward_access:false}))]}
window.supabase={createClient:()=>({
 auth:{getUser:async()=>({data:{user:{id:'qa-superadmin',email:'qa.admin@example.invalid'}}}),onAuthStateChange:()=>({data:{subscription:{unsubscribe(){}}}})},
 from:(name)=>{const q={select:()=>q,eq:()=>q,maybeSingle:async()=>({data:{role:'admin',is_active:true}}),single:async()=>({error:{message:'Outside fixture scope'}})};return q;},
 rpc:async(name,a={})=>{calls.push([name,structuredClone(a)]);let data;
 if(name==='orbit_subsidiary_registry'){
  if(!canManage)return {data:{can_manage:false,super_admin_count:2,subsidiaries:[],memberships:[]}};
  if(a.p_action==='create')subsidiaries.push({id:'new-draft',name:a.p_details.name,status:'draft'});
  if(a.p_action==='membership'){memberships=memberships.filter(m=>!(m.subsidiary_id===a.p_details.subsidiary_id&&m.email===a.p_details.email));memberships.push(a.p_details)}
  data={can_manage:true,super_admin_count:2,subsidiaries,memberships};
 }else if(name==='orbit_executive_kit_v1'){
  if(!canManage)return {error:{message:'Super Admin required'}};
  if(a.p_action==='set'){if(a.p_subsidiary!=='active'||a.p_expected_role!==activeRole)return {error:{message:'Appointment conflict'}};activeRole=a.p_role}
  data={rows:rows()};
 }else if(name==='orbit_subsidiary_setup_v1'){
  if(!canManage)return {error:{message:'Super Admin required'}};
  const s=subsidiaries.find(x=>x.id===a.p_subsidiary);if(!s)return {error:{message:'Unknown fixture subsidiary'}};
  const d=drafts[s.id]??={revision:0,step:1,answers:{}};
  if(a.p_action==='save'){if(a.p_revision!==d.revision)return {error:{message:'ORBIT_SETUP_CONFLICT'}};d.revision++;d.step=a.p_step;d.answers[String(a.p_step)]=a.p_note}
  data={...d,subsidiary_id:s.id,status:s.status,name:s.name,members:memberships.filter(m=>m.subsidiary_id===s.id),activation_allowed:false,blocks:['Staging acceptance required','Activation blocked']};
 }else if(name==='orbit_admin_members'||name==='orbit_executive_authorisations'||name==='orbit_recording_settings')data=[];
 else if(name==='orbit_recording_storage')data={records:0,logical_bytes:0,allocated_bytes:0,warning_bytes:1};
 else return {error:{message:'Outside fixture scope'}};
 return {data:structuredClone(data)};
 }
})};
`;
const root=path.resolve(__dirname,'..'), output=path.resolve(process.env.ORBIT_QA_SCREENSHOTS||'orbit-qa-screenshots');
(async()=>{
 const opts={headless:true};if(process.env.CHROMIUM_PATH)opts.executablePath=process.env.CHROMIUM_PATH;
 const browser=await chromium.launch(opts);
 try{
  fs.mkdirSync(output,{recursive:true});
  for(const viewport of [{width:1280,height:800},{width:375,height:812}]){
   const page=await browser.newPage({viewport,hasTouch:viewport.width<700});
   const errors=[];page.on('pageerror',e=>errors.push(e.message));
   await page.route(/^https?:\/\//,r=>r.request().url().includes('/supabase-js@2/dist/umd/supabase.min.js')?r.fulfill({contentType:'application/javascript',body:fixture}):r.abort());
   await page.goto(pathToFileURL(path.join(root,'admin.html')).href);
   await page.getByRole('button',{name:'Subsidiaries',exact:true}).click();
   await page.locator('#execKitFilter').locator('option[value="ops"]').waitFor({state:'attached'});
   await page.selectOption('#execKitFilter','ops');
   assert.match(await page.locator('#execKitRows').innerText(),/Draft — not enabled/);
   await page.selectOption('#execKitFilter','jev');
   assert.match(await page.locator('#execKitRows').innerText(),/No appointments/);
   await page.selectOption('#execKitFilter','legacy');
   assert.match(await page.locator('#execKitRows').innerText(),/Protected/);
   assert.equal(await page.locator('#execKitRows select').count(),0);
   await page.selectOption('#execKitFilter','active');
   await page.locator('#execKitRows select').selectOption('none');
   page.once('dialog',d=>d.accept());await page.locator('#execKitRows').getByRole('button',{name:'Save',exact:true}).click();
   await page.waitForFunction(()=>document.querySelector('#execKitStatus').textContent==='Appointment saved.');
   assert.match(await page.locator('#execKitRows').innerText(),/Not allowed/);
   await page.selectOption('#setupTarget','ops');
   await page.locator('#setupNote').waitFor({state:'visible'});
   await page.waitForFunction(()=>!document.querySelector('#setupSave').disabled);
   await page.fill('#setupNote','Sample saved configuration');
   await page.click('#setupNext');
   await page.waitForFunction(()=>document.querySelector('#setupStep').value==='2');
   await page.selectOption('#setupTarget','jev');
   await page.waitForFunction(()=>!document.querySelector('#setupSave').disabled);
   await page.selectOption('#setupTarget','ops');
   await page.waitForFunction(()=>document.querySelector('#setupNote').value==='Sample saved configuration');
   await page.fill('#setupNote','Unsaved note');
   page.once('dialog',d=>d.dismiss());await page.selectOption('#setupTarget','jev');
   assert.equal(await page.locator('#setupTarget').inputValue(),'ops');
   assert.equal(await page.locator('#setupNote').inputValue(),'Unsaved note');
   await page.selectOption('#execKitFilter','');
   assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+1),'Horizontal page overflow');
   if(viewport.width<700){for(const id of ['#setupTarget','#setupStep','#setupNote','#setupSave','#tenantEmail','#tenantSave'])assert((await page.locator(id).boundingBox()).height>=44,id+' height');}
   const field=await page.locator('#setupTarget').boundingBox(), peer=await page.locator('#setupStep').boundingBox();
   if(viewport.width<700)assert(peer.y>=field.y+field.height);else assert(Math.abs(peer.y-field.y)<3);
   await page.screenshot({path:path.join(output,'admin-'+viewport.width+'.png'),fullPage:true});
   await page.evaluate(()=>qa.revoke());await page.click('#tenantRefresh');
   await page.waitForFunction(()=>document.querySelector('#setupNote').value===''&&document.querySelector('#setupSave').disabled&&document.querySelector('#execKitRows').children.length===0);
   assert.equal(await page.locator('#tenantEmail').inputValue(),'');
   assert.deepEqual(errors,[]);
   await page.close();console.log('PASS '+viewport.width+'px admin appointment, wizard, revocation, touch/overflow and screenshot fixture');
  }
 }finally{await browser.close()}
})().catch(e=>{console.error(e.message);process.exitCode=1});
