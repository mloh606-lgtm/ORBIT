'use strict';
const {readFileSync}=require('node:fs'),{join}=require('node:path');
const read=n=>readFileSync(join(__dirname,'..',n),'utf8'),assert=require('node:assert/strict');
(async()=>{
let checks=0;const check=(v,msg)=>{assert.ok(v,msg);checks++};
const admin=read('admin.html'),health=read('system-health.html');
for(const src of [admin,health])for(const m of src.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi))if(!/\bsrc\s*=/.test(m[1])){new Function(m[2]);checks++}
check(!admin.includes('scoped-profile')&&!admin.includes('scoped-recovery')&&!admin.includes('scoped-access'),'single shared settings sections');
check(!admin.includes('Original NexPipo settings')&&!admin.includes('Group system tools'),'no redirect section');
check(admin.includes("groups.push(['Group system',['recording','deployment']])")&&admin.includes('if(scope.superAdmin)'),'group controls isolated');
check(admin.includes("initGroupSystemSettings(sid)")&&admin.includes("initGroupSystemSettings(legacyId)"),'same group system initializer');
check((admin.match(/id="workspaceRecoveryOpen"/g)||[]).length===1&&admin.includes('orbit_recovery_status_v5'),'one recovery entry');
check(admin.includes("'./system-health.html?subsidiary='+encodeURIComponent(scope.sid)"),'health scope propagated');
check(admin.includes("Historical NexPipo repairs"),'legacy-only exceptional repairs labelled');
check(health.includes("p_subsidiary:sid,p_id:t.id")&&health.includes("p_expected_version:t.version??null"),'repair scope and version');
check(health.includes("const action=!r.can_repair?null:"),'read-only scope cannot render repair action');
const loadFn=health.match(/async function load\(success='Health checks refreshed\.'\)\{[\s\S]*?\}\}async function boot/)[0].replace(/async function boot$/,'');
const controls={};const $=id=>controls[id]??(controls[id]={textContent:'',disabled:false,hidden:true});
let record={subsidiary_id:'A',exceptions:[],history:[]},renders=0,messages=[];
const client={rpc:async(name,args)=>{check(name==='orbit_workspace_health_v1'&&args.p_subsidiary==='A','health RPC scoped');return {data:record}}};
const api=new Function('$','client','render','msg',"let busy=false,report=null,sid='A';"+loadFn+";return {load,report:()=>report}")($,client,()=>renders++,v=>messages.push(v));
await api.load();check(renders===1&&$('app').hidden===false,'health displayed');
record={subsidiary_id:'B',exceptions:[],history:[]};await api.load();check(renders===1&&$('app').hidden===true&&messages.at(-1).includes('Invalid workspace health response'),'mismatch hidden');
console.log(checks+' F25 settings navigation and health checks passed');
})().catch(e=>{console.error(e);process.exitCode=1});
