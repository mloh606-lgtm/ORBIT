const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const source=fs.readFileSync(require('node:path').join(__dirname,'../index.html'),'utf8');
const helpers=source.slice(source.indexOf('// A tab-specific lease'),source.indexOf('const deepCopy'));
const program=helpers+`
(async()=>{
 const acquired=await orbitEditOpen('a1',true);assert.equal(acquired.acquired,true);
 const first=orbitEditLease.token;assert.equal(orbitEditLease.id,'a1');orbitEditAttach('a1');assert.equal(form.dataset.orbitEditActivity,'a1');
 assert.equal(await orbitEditCheckForm(form),true);
 orbitEditWriteRequest({activities:[]});assert.equal(calls.at(-1)[0],'orbit_shared_ui_write_v2');assert.equal(calls.at(-1)[1].p_edit_token,first);assert.equal(calls.at(-1)[1].p_subsidiary,'legacy-fixture');
 await orbitEditRelease();assert.equal(orbitEditLease,null);assert.equal(calls.at(-1)[1].p_action,'release');
 orbitEditWriteRequest({});assert.equal(calls.at(-1)[0],'orbit_shared_ui_write_v2');assert.equal(calls.at(-1)[1].p_edit_token,null);
 mode='locked';const denied=await orbitEditOpen('a1',true);assert.match(denied.message,/Stephanie is currently editing/);assert.equal(orbitEditLease,null);
 mode='open';assert.equal((await orbitEditOpen('a1',true)).acquired,true);assert.notEqual(orbitEditLease.token,first);
 mode='locked';assert.equal(await orbitEditRenew(orbitEditLease),false);assert.equal(orbitEditLease.lost,true);assert.equal(await orbitEditCheckForm(form),false);
})()`;
const ctx={selectedScope:{subsidiary_id:'legacy-fixture',status:'legacy'},scoped:()=>false,accountKey:k=>k,assert,calls:[],crypto:require('node:crypto').webcrypto,console,Date,setInterval:()=>1,clearInterval:()=>{},setTimeout:()=>1,clearTimeout:()=>{},cloudReady:true,cloudRevision:12,cloudBase:null,cloudWritePromise:null,data:{activities:[]},cloudWriting:false,mode:'open',form:{dataset:{},isConnected:true,addEventListener(){},querySelector(){return null},querySelectorAll(){return []},insertAdjacentHTML(){}},html:String,toast(){},cloudClient:{rpc(name,params){ctx.calls.push([name,params]);return Promise.resolve({data:12})}},cloudActivityRpc(name,params){ctx.calls.push([name,params]);return Promise.resolve({data:params.p_action==='release'?{released:true}:ctx.mode==='locked'?{acquired:false,locked:true,editor:'Stephanie',revision:12}:{acquired:true,lease_seconds:90,revision:12}})},document:{getElementById(){return ctx.form}}};
(async()=>{await vm.runInNewContext(program,ctx);assert.ok(source.includes('checklistView(a,Boolean(lockNotice))'));assert.ok(source.includes('activityPopupActions(a,Boolean(lockNotice))'));assert.ok(source.includes('orbitEditPermit'));console.log('PASS activity lease: acquire, token routing, named read-only lock, renew, release, lost lock, fresh token and legacy RPC when unlocked')})().catch(e=>{console.error(e);process.exitCode=1});
