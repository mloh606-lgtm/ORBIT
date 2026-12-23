'use strict';
const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),http=require('node:http');
const root=path.join(__dirname,'..'), legacy='e572a86b-aba4-422f-b404-2d28f30eb324',active='4ebdda68-9486-42c4-9db3-1668b2784820',draft='d47db903-1ffc-43ce-adad-4e1b15892479';
const sdk=`
const legacy='${legacy}',active='${active}',requested=new URLSearchParams(location.search).get('subsidiary');
const roster=[{member_slot:1,display_name:'Fixture One',role:'admin'},{member_slot:8,display_name:'Fixture Eight',role:'admin'}];
const members=[{id:'m1',name:'Fixture One',color:'#7762D9'},{id:'m8',name:'Fixture Eight',color:'#26A99B'}];
const payload=(id,title,owner)=>({version:2,members,customers:[],notes:[],sprints:[],activeUserId:'m1',isSample:false,activities:[{id,title,createdBy:owner,ownerId:owner,assignedBy:owner,date:'2026-12-23',startDate:'2026-12-23',type:'To-do',status:'Planned',stage:'To do',priority:'Normal',notes:'',customerId:'',time:'',location:'',storyPoints:2,progress:0,blocked:false,sprintId:'',dependsOn:'',coLeadId:''}]});
let scoped=payload('scoped','PipoNex fixture task','m8'),base=payload('legacy','NexPipo fixture task','m1'),rev=1,cb;
window.calls=[];window.supabase={createClient:()=>({auth:{getUser:async()=>({data:{user:{id:'fixture-user',email:'fixture@example.invalid'}}}),getSession:async()=>({data:{session:{user:{id:'fixture-user'},access_token:'fixture',expires_at:Date.now()/1000+3600}}}),onAuthStateChange:f=>{cb=f},signOut:async()=>cb('SIGNED_OUT',null)},rpc:async(n,a={})=>{
 window.calls.push([n,a.p_subsidiary||null]);if(n==='orbit_workspace_directory_v1')return {data:[{subsidiary_id:legacy,name:'NexPipo',status:'legacy',persona:'admin',executive_role:'ceo'},{subsidiary_id:active,name:'PipoNex Ops',status:'active',persona:'admin',executive_role:'coo',member_slot:8}]};
 if(n==='orbit_shared_ui_context_v2'&&a.p_subsidiary===legacy)return {data:{subsidiary_id:legacy,name:'NexPipo',persona:'admin',executive_role:'ceo',member_slot:1,payload:base,revision:1,roster}};
 if(n==='orbit_shared_ui_revision_v2')return {data:a.p_subsidiary===active?rev:1};
 if(n==='orbit_shared_ui_context_v2'&&a.p_subsidiary===active)return {data:{subsidiary_id:active,name:'PipoNex Ops',persona:'admin',executive_role:'coo',member_slot:8,payload:scoped,revision:rev,roster}};
 if(n==='orbit_shared_ui_write_v2'&&a.p_subsidiary===active&&a.p_expected_revision===rev){scoped=structuredClone(a.p_payload);return {data:++rev}}
 if(n==='orbit_shared_ui_activity_v2'&&[legacy,active].includes(a.p_subsidiary))return {data:[]};
 if(n==='orbit_shared_ui_lease_v2'&&a.p_subsidiary===active)return {data:{revision:rev,locked:false,acquired:true,lease_seconds:90}};
 if(n==='orbit_team_roster')return {data:roster};if(n==='orbit_valid_harvest_credits'||n==='orbit_activity_feed')return {data:[]};
 if(n==='orbit_capacity_baseline')return {data:{days:30,points:20,recovery:0,revision:0}};
 if(n==='orbit_shared_capacity_v3'&&a.p_subsidiary===active)return {data:{subsidiary_id:active,days:30,points:20,recovery:0,revision:0}};
 if(n==='orbit_cookie_refresh')return {data:null};
 return {error:{message:'Unexpected RPC '+n}};
 },from:t=>{window.calls.push(['from:'+t]);const q={select:()=>q,eq:()=>q,order:()=>q,range:()=>q,single:async()=>({data:t==='orbit_allowed_emails'?{member_slot:1,role:'admin',is_active:true}:{payload:base,revision:1}}),maybeSingle:async()=>({data:{organisation_name:'NexPipo',workspace_name:'ORBIT'}}),then:resolve=>resolve({data:[]})};return q}
 })};
`;
(async()=>{const server=http.createServer((req,res)=>{const u=new URL(req.url,'http://localhost'),f=path.join(root,u.pathname==='/'?'index.html':u.pathname.slice(1));if(!f.startsWith(root+path.sep)||!fs.existsSync(f)){res.writeHead(404).end();return}res.setHeader('Content-Type',f.endsWith('.html')?'text/html; charset=utf-8':f.endsWith('.js')?'application/javascript':f.endsWith('.css')?'text/css':f.endsWith('.webp')?'image/webp':f.endsWith('.svg')?'image/svg+xml':'application/octet-stream');res.end(fs.readFileSync(f))});await new Promise(r=>server.listen(0,'127.0.0.1',r));const url='http://127.0.0.1:'+server.address().port;
const browser=await chromium.launch({executablePath:process.env.CHROMIUM_PATH||'/usr/bin/chromium',headless:true,args:['--no-sandbox']});
try{for(const viewport of [{width:1280,height:800},{width:375,height:812}]){
 const page=await browser.newPage({viewport}),errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.route('**/*',r=>r.request().url().includes('supabase.min.js')?r.fulfill({contentType:'application/javascript',body:sdk}):r.request().url().startsWith(url)?r.continue():r.abort());
 await page.goto(url+'/index.html?subsidiary='+legacy);await page.locator('body.orbit-ready').waitFor();const legacyNav=await page.locator('#mobileNav button').allTextContents();const legacySidebar=await page.locator('#sidebarNav .nav-button').allTextContents();
 assert(await page.locator('#orbitWorkspaceSelector').isVisible());await page.selectOption('#orbitWorkspaceSelector',active);await page.waitForURL('**/index.html?subsidiary='+active);await page.locator('body.orbit-ready').waitFor();assert.match(await page.locator('#orbitHeaderGreeting').textContent(),/Fixture Eight/);
 assert.deepEqual(await page.locator('#mobileNav button').allTextContents(),legacyNav);assert.deepEqual(await page.locator('#sidebarNav .nav-button').allTextContents(),legacySidebar);
 assert.equal(await page.locator('#orbitWorkspaceSelector').inputValue(),active);
 assert.equal(await page.getByText('NexPipo fixture task',{exact:true}).count(),0);
 const calls=await page.evaluate(()=>window.calls);assert(!calls.some(c=>c[0].startsWith('from:')||(!c[0].startsWith('orbit_shared_ui_')&&!['orbit_workspace_directory_v1','orbit_shared_capacity_v3'].includes(c[0]))),JSON.stringify(calls));
 assert(calls.filter(c=>c[0].startsWith('orbit_shared_ui_')||c[0]==='orbit_shared_capacity_v3').every(c=>c[1]===active));
 await page.locator('#orbitHeaderCreate').click();await page.locator('#activeForm').waitFor();await page.locator('#f_title').fill('New shared fixture');await page.locator('#activeForm button[type=submit]').click();await page.waitForFunction(()=>window.calls.some(c=>c[0]==='orbit_shared_ui_write_v2'));
 await page.waitForFunction(()=>document.querySelector('#orbitCloudTopStatus')?.textContent.includes('Cloud saved'));
 const max=await page.evaluate(()=>document.documentElement.scrollWidth);assert(max<=viewport.width+1,'horizontal overflow '+max);
 if(viewport.width<600){assert(await page.locator('#mobileNav').isVisible());await page.locator('#orbitMoreNav').click();assert(await page.locator('#orbitMorePanel').isVisible());await page.locator('#orbitMoreClose').click()}
 fs.mkdirSync(path.join(root,'orbit-qa-screenshots'),{recursive:true});await page.screenshot({path:path.join(root,'orbit-qa-screenshots','shared-'+viewport.width+'.png')});
 await page.goto(url+'/workspaces.html');await page.locator('#directory').waitFor({state:'visible'});assert.equal(await page.getByRole('link',{name:'Open ORBIT',exact:true}).count(),1);await page.selectOption('#workspace',active);await page.getByRole('link',{name:'Open ORBIT',exact:true}).click();await page.locator('body.orbit-ready').waitFor();assert(page.url().includes('/index.html?subsidiary='+active));
 await page.goto(url+'/workspaces.html?subsidiary='+active+'&panel=meetingAgenda');await page.locator('.orbit-shared-register-overlay').waitFor({state:'visible'});await page.getByText('PipoNex Ops · Meeting agenda',{exact:true}).waitFor();assert.equal(await page.locator('#pilot').count(),0);await page.locator('.orbit-shared-register-overlay').getByRole('button',{name:'Close',exact:true}).first().click();
 await page.goto(url+'/index.html?subsidiary='+draft);await page.getByText('Requested workspace is not authorised',{exact:false}).waitFor();assert(!await page.locator('body.orbit-ready').count());assert(!await page.evaluate(()=>window.calls.some(c=>c[0].startsWith('from:')||c[0].startsWith('orbit_shared_ui_'))));
 assert.deepEqual(errors,[]);await page.close();console.log('PASS shared full shell '+viewport.width+'px, same menus, switch, scope-only requests, create, draft denial, no overflow');
 }}finally{await browser.close();server.close()}
})().catch(e=>{console.error(e);process.exit(1)});
