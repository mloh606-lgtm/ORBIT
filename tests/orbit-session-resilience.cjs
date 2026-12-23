const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const html=fs.readFileSync(process.argv[2]||path.join(__dirname,'../index.html'),'utf8'),js=html.match(/<script>([\s\S]*?)<\/script>/)[1];
new vm.Script(js);
const take=(a,b)=>{let x=js.indexOf(a),y=js.indexOf(b,x+a.length);assert(x>=0&&y>x,a);return js.slice(x,y)};
const localStorage={m:new Map(),getItem(k){return this.m.get(k)||null},setItem(k,v){this.m.set(k,v)},removeItem(k){this.m.delete(k)}};
const ctx=vm.createContext({selectedScope:{subsidiary_id:'legacy-fixture',status:'legacy'},scopeDirectory:[],scopeReadOnly:false,scoped:()=>false,accountKey:k=>k,mkSample:()=>({activities:[]}),document:{getElementById:()=>({replaceChildren(){}})},Date,Map,Set,Promise,JSON,AbortController,setTimeout,clearTimeout,clearInterval,localStorage,normaliseAgile:x=>x,validShape:x=>!!x.activities,cloudStatusSet:s=>ctx.status=s,toast:s=>{},console:{error(){},warn(){}},window:{},cloudAuthForm:()=>{},cloudAuthMessage:()=>{},activityInbox:[],activityInboxError:false});
vm.runInContext(take('const CLOUD_BACKUP_KEY','function cloudEmpty(')+take('function cloudDone(','let cloudRefreshing=false,'),ctx);
const run=x=>vm.runInContext(x,ctx);
const session={access_token:'mock',expires_at:Math.floor(Date.now()/1000)+3600,user:{id:'u1'}};
const base={activities:[{id:'task',status:'Planned',stage:'To do',title:'Before'}],activeUserId:'m1',isSample:false};
ctx.base=base;ctx.local={...base,activities:[{...base.activities[0],title:'After'}]};
ctx.remote=base;ctx.rev=10;ctx.auth={getSession:async()=>({data:{session}}),refreshSession:async()=>({data:{session}})};
ctx.rpc=async()=>({data:[],error:null});
run('let data=deepCopy(local);cloudBase=deepCopy(base);cloudRevision=10;cloudReady=true;cloudSessionUserId="u1";cloudClient={rpc,auth};function cloudRead(){return Promise.resolve({payload:remote,revision:rev})}function cloudSetData(x){data=x}');
(async()=>{
 assert.equal(run("cloudFailureKind({error:{code:'55P03'},status:500})"),'transient');
 assert.equal(run("cloudFailureKind({error:{code:'42501'},status:403})"),'permanent');
 assert.equal(run("cloudFailureKind({error:{code:'40001'},status:409})"),'revision');
 let reads=0,refreshes=0,calls=0;
 ctx.auth.getSession=async()=>{reads++;return {data:{session:{...session,expires_at:0}}}};
 ctx.auth.refreshSession=async()=>{refreshes++;return {data:{session}}};
 await Promise.all([run('cloudEnsureSession()'),run('cloudEnsureSession()')]);assert.equal(reads,1);assert.equal(refreshes,1);
 ctx.auth.getSession=async()=>({data:{session}});ctx.rpc=async()=>{calls++;return calls===1?{error:{message:'JWT expired'},status:401}:{data:[],error:null}};run('cloudClient={rpc,auth}');
 assert.equal((await run("cloudActivityRpc('orbit_activity_feed',{})")).error,null);assert.equal(calls,2);assert.equal(refreshes,2);
 // Missing session cannot call a protected RPC; local changes are archived.
 ctx.auth.getSession=async()=>({data:{session:null}});calls=0;ctx.rpc=async()=>{calls++;return {data:[]}};run('cloudClient={rpc,auth}');
 assert((await run("cloudActivityRpc('orbit_activity_feed',{})")).error);assert.equal(calls,0);assert.equal(run('cloudReady'),false);assert(localStorage.getItem('orbit_v3_pending_sync'));
 // A timed-out write committed at the server; no duplicate write is issued.
 ctx.auth.getSession=async()=>({data:{session}});ctx.remote=ctx.local;ctx.rev=11;calls=0;ctx.rpc=async()=>{calls++;return {error:{message:'Gateway timeout'},status:504}};
 run('cloudClient={rpc,auth};cloudReady=true;selectedScope={subsidiary_id:"legacy-fixture",status:"legacy"};cloudSessionUserId="u1";cloudBase=deepCopy(base);data=deepCopy(local);cloudRevision=10;cloudRetryAfter=0');
 assert.equal(await run('cloudWrite()'),true);assert.equal(calls,1);assert.equal(run('cloudRevision'),11);assert.equal(run('data.activities[0].title'),'After');
 // A timeout that did not commit is retried only after inspecting the unchanged revision.
 ctx.remote=base;ctx.rev=10;calls=0;ctx.rpc=async()=>++calls===1?{error:{message:'Gateway timeout'},status:504}:{data:11,error:null};
 run('cloudClient={rpc,auth};cloudBase=deepCopy(base);data=deepCopy(local);cloudRevision=10;cloudRetryAfter=0');assert.equal(await run('cloudWrite()'),true);assert.equal(calls,2);
 // Failed edits during cooldown remain backed up and requests do not loop.
 run('cloudRetryAfter=Date.now()+60000;data.activities[0].title="new unsaved change"');assert.equal(await run('cloudWrite()'),false);assert.equal(calls,2);assert.equal(JSON.parse(localStorage.getItem('orbit_v3_pending_sync')).activities[0].title,'new unsaved change');
 // The browser deadline works even when the underlying request never resolves.
 ctx.never=new Promise(()=>{});assert.equal((await run('cloudBoundRequest(never,10)')).status,504);
 assert(html.includes('db:{retry:false}'));assert(html.includes('Date.now()-cloudMetadataLast<60000'));assert(html.includes('document.hidden||Date.now()<cloudRefreshAfter'));
 console.log('PASS session single-flight, expired/missing session, 401 recovery, safe timeout replay, cooldown draft persistence, deadline and polling safeguards');
})().catch(e=>{console.error(e);process.exitCode=1});
