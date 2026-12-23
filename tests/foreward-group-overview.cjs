const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const source=fs.readFileSync(path.join(__dirname,'../foreward.html'),'utf8');
assert.ok(source.includes('id="groupOverview"'));assert.ok(source.includes('Detailed actions below still apply to NexPipo only.'));
const code=source.slice(source.indexOf('let groupRequest=null;'),source.indexOf('function invalidateExecutive(){'));
const map=new Map();
function node(){return {open:false,hidden:false,textContent:'',style:{},children:[],replaceChildren(){this.children=[]},append(...children){this.children.push(...children)},addEventListener(){}}}
const $=id=>{if(!map.has(id))map.set(id,node());return map.get(id)};
let waiting, calls=0;
const ctx={assert,$,document:{createElement:node},activeSession:{access_token:'mock',user:{id:'u'}},access:{executive_role:'ceo'},bootGeneration:1,U:'https://example.invalid',K:'fixture',AbortController,setTimeout,clearTimeout,fetch:async()=>{calls++;return {ok:true,json:async()=>waiting?await waiting:{subsidiaries:[{name:'NexPipo',activities:7,open_activities:3}],total_activities:7,open_activities:3}}},getCalls:()=>calls,setWaiting:p=>{waiting=p}};
const p=code+`
(async()=>{
 const root=$('groupOverview');root.open=false;await loadGroupOverview();assert.equal(getCalls(),0);
 root.open=true;await loadGroupOverview();assert.equal(getCalls(),1);assert.equal($('groupOverviewStatus').textContent,'1 authorised live workspace · 3 open / 7 total activities');assert.equal($('groupOverviewRows').children.length,1);
 access.executive_role='none';await loadGroupOverview();assert.equal(getCalls(),1);assert.equal($('groupOverviewRows').children.length,0);
 access.executive_role='ceo';let finish;setWaiting(new Promise(r=>finish=r));const job=loadGroupOverview();await Promise.resolve();clearGroupOverview();bootGeneration++;finish({subsidiaries:[{name:'Old scope',activities:8,open_activities:4}],total_activities:8,open_activities:4});await job;
 assert.equal($('groupOverviewRows').children.length,0);assert.equal($('groupOverview').hidden,true);assert.equal($('groupOverviewStatus').textContent,'');
})()`;
vm.runInNewContext(p,ctx).then(()=>console.log('PASS group overview lazy fetch, authorised results, role gate and stale-session response discard')).catch(e=>{console.error(e);process.exitCode=1});
