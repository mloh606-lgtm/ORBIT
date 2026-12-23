const vm=require('node:vm'),fs=require('node:fs'),assert=require('node:assert/strict');
const html=fs.readFileSync(require('node:path').join(__dirname,fs.existsSync(__dirname+'/foreward.html')?'foreward.html':'../foreward.html'),'utf8');
const start=html.indexOf('let initPromise=null,bootGeneration=0,'),end=html.indexOf('\nconst customers=',start);
const source=html.slice(start,end);
const group={subsidiaries:[{name:'NexPipo',executive_role:'ceo',status:'legacy',activities:0,open_activities:0}],total_activities:0,open_activities:0};
const snapshot={authorized:true,legacy_authorized:true,executive_role:'ceo',group,workspace:{activities:[],customers:[],members:[]},tray:[],commitments:[],outcomes:[],organisation:{organisation_name:'Fixture'}};
const session={access_token:'fixture-token',user:{id:'u1',email:'fixture@example.test'}};
function fixture(handler){
 let calls=0,renders=0;const elements=new Map();
 const get=id=>{if(!elements.has(id)){const classes=new Set(id==='app'||id==='signIn'||id==='restricted'?['hidden']:[]);elements.set(id,{hidden:id==='bootActions',textContent:'',disabled:false,classList:{contains:x=>classes.has(x),add:x=>classes.add(x),toggle:(x,v)=>{if(v)classes.add(x);else classes.delete(x)}},setAttribute(){},removeAttribute(){},addEventListener(){},replaceChildren(){},append(){}})}return elements.get(id)};
 const ctx=vm.createContext({document:{createElement:()=>({style:{},append(){},textContent:''})},timing:{},domReady:Promise.resolve(),invalidatePreparedScreens(){},publishStartupTiming(){},console:{info(){}},performance,AbortController,setTimeout,clearTimeout,U:'https://fixture.invalid',K:'fixture-key',$:get,visible:(id,yes)=>get(id).classList.toggle('hidden',!yes),user:null,access:null,workspace:{},tray:[],deferred:new Set(),ownerFilter:null,riskOnly:false,loading:false,window:{ORBIT_ORGANISATION:{clear(){},hydrate(){return false}}},notice(){},loginFeedback(){},render(){renders++},fetch:async(url,opts)=>{calls++;assert.equal(opts.headers.Authorization,'Bearer fixture-token');assert.equal(opts.cache,'no-store');assert.equal(url,'https://fixture.invalid/rest/v1/rpc/foreward_bootstrap_v1');return handler(calls,opts)}});
 vm.runInContext(source,ctx);
 const run=code=>vm.runInContext(code,ctx);ctx.s=session;return {ctx,run,get,calls:()=>calls,renders:()=>renders};
}
const response=(body,status=200)=>({status,ok:status===200,json:async()=>body});
const visible=(f,id)=>!f.get(id).classList.contains('hidden');
(async()=>{
 let n=0;
 for(let i=0;i<20;i++){
  const f=fixture(async()=>response(snapshot));f.run('acceptSession(s)');const a=f.run('init()'),b=f.run('init()');assert.equal(a,b);assert.equal(f.get('bootActions').hidden,true);await a;assert(visible(f,'app'));assert.equal(f.calls(),1);assert.equal(f.renders(),1);assert.equal(f.get('bootStatus').hidden,true);n++;
 }
 let f=fixture(async()=>response({authorized:false}));f.run('acceptSession(s)');await f.run('init()');assert(visible(f,'restricted'));assert(!visible(f,'app'));assert.equal(f.renders(),0);n++;
 f=fixture(async()=>response({},401));f.run('acceptSession(s)');await f.run('init()');assert(visible(f,'signIn'));assert(!visible(f,'app'));n++;
 f=fixture(async()=>response(snapshot));f.run('acceptSession(null)');await f.run('init()');assert(visible(f,'signIn'));assert.equal(f.calls(),0);n++;
 f=fixture(async n=>n===1?response({},503):response(snapshot));f.run('acceptSession(s)');await f.run('init()');assert.equal(f.get('bootActions').hidden,false);assert(!visible(f,'app'));await f.run('init()');assert(visible(f,'app'));assert.equal(f.get('bootActions').hidden,true);assert.equal(f.calls(),2);n++;
 let resolve;f=fixture(()=>new Promise(r=>{resolve=r}));f.run('acceptSession(s)');let p=f.run('init()');f.run('acceptSession(null);showLogin()');resolve(response(snapshot));await p;assert(!visible(f,'app'));assert.equal(f.renders(),0);n++;
 f=fixture(async()=>response(snapshot));f.run('acceptSession(s)');await f.run('init()');await f.run('load()');assert.equal(f.renders(),1);assert.equal(f.calls(),2);n++;
 f=fixture(async n=>n===1?response(snapshot):response({authorized:false}));f.run('acceptSession(s)');await f.run('init()');await f.run('load()');assert(visible(f,'restricted'));assert(!visible(f,'app'));n++;
 let domResolve;f=fixture(async()=>response(snapshot));f.ctx.domReady=new Promise(r=>domResolve=r);f.run('acceptSession(s)');p=f.run('init()');await new Promise(r=>setImmediate(r));assert.equal(f.calls(),1);assert.equal(f.renders(),0);assert(!visible(f,'app'));domResolve();await p;assert(visible(f,'app'));n++;
 const sister={authorized:true,legacy_authorized:false,group:{subsidiaries:[{name:'JEV',executive_role:'coo',status:'active',activities:1,open_activities:1}],total_activities:1,open_activities:1}};
 f=fixture(async()=>response(sister));f.run('acceptSession(s)');assert.equal(await f.run('init()'),true);assert(!visible(f,'app'));assert.equal(f.get('groupOverview').hidden,false);assert.equal(f.get('openExecutiveSearch').hidden,true);assert.equal(f.get('legacyOrbitLink').hidden,true);assert.equal(f.run('access.role'),'group');assert.equal(f.calls(),1);n++;
 f=fixture(async n=>response(n===1?snapshot:sister));f.run('acceptSession(s)');await f.run('init()');await f.run('load(true)');assert(!visible(f,'app'));assert.equal(f.run('Object.keys(workspace).length'),0);assert.equal(f.run('access.role'),'group');n++;
 f=fixture(async()=>response({...sister,workspace:snapshot.workspace}));f.run('acceptSession(s)');assert.equal(await f.run('init()'),false);assert(!visible(f,'app'));n++;
 console.log(n+' startup logic tests passed (mocked session, RPC and DOM).');
})().catch(e=>{console.error(e);process.exit(1)});
