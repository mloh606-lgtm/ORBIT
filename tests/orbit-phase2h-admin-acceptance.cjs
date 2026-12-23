const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const html=fs.readFileSync('admin.html','utf8');
const source=html.slice(html.indexOf(' let tenantState=null'),html.indexOf(' async function boot(){'));
function element(){return {children:[],value:'',textContent:'',disabled:false,append(...v){this.children.push(...v);if(!this.value&&v[0]?.value)this.value=v[0].value;this.options=this.children},replaceChildren(){this.children=[];this.options=[];this.value='';this.textContent=''},insertRow(){const r=element();this.children.push(r);return r},insertCell(){const r=element();this.children.push(r);return r},addEventListener(){},setAttribute(){},focus(){}}}
const controls=new Map(),$=id=>{if(!controls.has(id))controls.set(id,element());return controls.get(id)};
const subs=[{id:'a',name:'JEV',status:'draft'},{id:'b',name:'PipoNex Ops',status:'draft'}];
const snapshot={subsidiary_id:'a',status:'draft',step:2,revision:4,answers:{2:'Saved note'},members:[{email:'fixture@example.invalid',display_name:'Fixture',persona:'admin',active:true,slot:null}],blocks:['Activation gated']};
let completeSave, rejectRegistry=false, calls=[], allowDiscard=false;
const context=vm.createContext({assert,$,subs,snapshot,document:{createElement:element},Option:function(label,value){this.textContent=label;this.value=value},confirm:()=>allowDiscard,calls,client:{rpc:async(name,args)=>{calls.push([name,args]);if(name==='orbit_subsidiary_registry'){if(rejectRegistry)return {error:{message:'registry lost'}};return {data:{can_manage:true,subsidiaries:subs,memberships:[]}}}if(name==='orbit_executive_kit_v1')return {data:{rows:[]}};if(args.p_action==='save')return new Promise(resolve=>completeSave=resolve);return {data:snapshot}}}});
vm.runInContext(source,context);
const run=x=>vm.runInContext(x,context);
(async()=>{
 run("tenantState={can_manage:true,subsidiaries:subs,memberships:[]};setupInit();$('setupTarget').value='a';setupShow(snapshot)");
 assert.equal($('setupNote').value,'Saved note');assert.equal($('setupSave').disabled,false);
 $('setupNote').value='Unsaved note';$('setupNote').oninput();$('setupStep').value='3';$('setupStep').onchange();
 assert.equal($('setupStep').value,'2');assert.equal($('setupNote').value,'Unsaved note');
 $('setupTarget').value='b';$('setupTarget').onchange();assert.equal($('setupTarget').value,'a');
 // Execute save with pending response, then lose management permission.
 const pending=run('setupSave(true)');assert.equal($('setupSave').disabled,true);
 run("tenantState={can_manage:false,subsidiaries:subs,memberships:[]};tenantRender()");
 assert.equal($('setupNote').value,'');assert.equal($('setupMember').children.length,0);assert.equal($('setupReadiness').textContent,'');assert.equal($('setupSave').disabled,true);assert.equal($('tenantRows').children.length,0);
 completeSave({data:snapshot});await pending;assert.equal($('setupNote').value,'');assert.equal($('setupSave').disabled,true);
 // Reacquire verified access and resume saved step; empty appointment selection has explicit status.
 run("tenantState={can_manage:true,subsidiaries:subs,memberships:[]};$('setupTarget').value='a';setupShow(snapshot);execKitReady=true;execKitRender()");
 assert.equal($('setupNote').value,'Saved note');assert.equal($('execKitRows').children[0].children[0].textContent,'No appointments for this selection.');
 rejectRegistry=true;await run("tenantRun('list')");
 assert.equal($('setupNote').value,'');assert.equal($('setupStep').disabled,true);assert.equal($('tenantCreateButton').disabled,true);assert.equal($('execKitRows').children.length,0);assert.match($('tenantFeedback').textContent,/Refresh to verify access/);
 assert.match(html,/client\.auth\.onAuthStateChange\(\(event,session\)=>/);assert.match(html,/event==='SIGNED_OUT'/);assert.match(html,/location\.reload\(\)/);
 assert.match(html,/@media\(max-width:700px\).*subsidiaries.*min-height:44px/);
 console.log('PASS wizard saved-step resume, discard protection, permission-loss clearing, stale save response rejection, refresh fail-closed, empty filter state and mobile control source contract');
})().catch(e=>{console.error(e);process.exitCode=1});
