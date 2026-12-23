const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const s=fs.readFileSync(path.join(__dirname,'../admin.html'),'utf8');
for(const id of ['tenantStatus','tenantCreate','tenantMembership','tenantRows','tenantMemberRows','tenantFeedback']) assert.match(s,new RegExp('id="'+id+'"'));
assert.ok(s.includes("['subsidiaries','Subsidiaries']"));assert.ok(s.includes('Create draft'));assert.ok(s.includes('No invitations or live permissions are changed here.'));
const code=s.slice(s.indexOf(' let tenantState=null'),s.indexOf(' async function boot(){'));
const controls=new Map();const $=id=>{if(!controls.has(id))controls.set(id,{value:'',disabled:false,textContent:''});return controls.get(id)};
const program=code+`
(async()=>{
 tenantState={can_manage:false,subsidiaries:[]};tenantSetEnabled();assert.equal($('tenantName').disabled,true);assert.equal($('tenantSave').disabled,true);
 tenantState={can_manage:true,subsidiaries:[]};tenantSetEnabled();assert.equal($('tenantName').disabled,false);assert.equal($('tenantSave').disabled,true);
 tenantState={can_manage:true,subsidiaries:[{status:'draft'}]};tenantSetEnabled();assert.equal($('tenantSave').disabled,false);
 tenantBusy=true;tenantSetEnabled();assert.equal($('tenantSave').disabled,true);assert.equal($('tenantRefresh').disabled,true);tenantBusy=false;
 await tenantCall('membership',{subsidiary_id:'draft',email:'person@example.test',executive_role:'coo'});assert.equal(calls[0][0],'orbit_subsidiary_registry');assert.equal(calls[0][1].p_details.executive_role,'coo');
})()`;
const calls=[];const ctx={assert,$,calls,client:{rpc(name,args){calls.push([name,args]);return Promise.resolve({data:{saved:true}})}}};
vm.runInNewContext(program,ctx).then(()=>console.log('PASS draft subsidiary controls, permission gating, pending state and role submission')).catch(e=>{console.error(e);process.exitCode=1});
