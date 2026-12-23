'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const src=fs.readFileSync('index.html','utf8');
const cap=src.slice(src.indexOf('async function capacityRequest('),src.indexOf('\n\nfunction capacityLeafCandidates'));
const cookie=src.slice(src.indexOf('async function cookieLedgerRead('),src.indexOf('function cookieLedgerRows('));
let calls=[],reply=null,context={selectedScope:{subsidiary_id:'A'},cloudAuthEpoch:1,cloudReady:true,cloudIsAdmin:true,capacityBaseline:null,capacityBaselineBusy:false,capacityReservoirDays:30,capacityReservoirBudget:20,capacityRecoveryRate:0,scoped:()=>true,cloudClient:{rpc:async(n,a)=>{calls.push([n,a]);return typeof reply==='function'?reply():reply}},cloudBoundRequest:async p=>p,console:{warn(){}},toast(){},alert(){},confirm:()=>true,render(){}};
vm.createContext(context);vm.runInContext(cap+cookie+';this.api={capacityRequest,loadCapacityBaseline,saveCapacityBaseline,cookieLedgerRead}',context);
(async()=>{
 reply={data:{subsidiary_id:'A',revision:0,days:40,points:25,recovery:5}};await context.api.loadCapacityBaseline();assert.equal(context.capacityReservoirDays,40);assert.equal(calls.at(-1)[0],'orbit_shared_capacity_v3');assert.equal(calls.at(-1)[1].p_subsidiary,'A');
 await context.api.saveCapacityBaseline();assert.equal(calls.at(-1)[1].p_revision,0);
 reply={data:{subsidiary_id:'B',revision:1,days:80,points:100,recovery:50}};await context.api.loadCapacityBaseline();assert.equal(context.capacityBaseline,null);assert.equal(context.capacityReservoirDays,30);
 reply={error:{message:'RPC not installed'}};await context.api.loadCapacityBaseline();assert.equal(context.capacityBaseline,null);
 reply={data:[{id:1,member_id:'m8',delta_quarters:4}]};const rows=await context.api.cookieLedgerRead('team');assert.equal(rows.length,1);assert.equal(calls.at(-1)[0],'orbit_scoped_cookie_v3');assert.equal(calls.at(-1)[1].p_subsidiary,'A');
 reply=()=>{context.cloudAuthEpoch++;return {data:[]}};await assert.rejects(context.api.cookieLedgerRead('team'),/Workspace changed/);
 assert(!calls.some(([n])=>n==='orbit_capacity_baseline'||n==='orbit_cookie_refresh'));
 console.log('PASS capacity and cookie scoped RPC routing, revision, foreign response rejection, missing capability fallback and stale session rejection');
})().catch(e=>{console.error(e);process.exit(1)});
