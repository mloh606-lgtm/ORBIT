const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const html=fs.readFileSync(require('node:path').join(__dirname,'../admin.html'),'utf8');
const source=html.slice(html.indexOf(' function renderExecutiveMatrix(){'),html.indexOf(' async function fetchMembers(){'));
const fixture=[{member_slot:1,display_name:'CEO',role:'admin',is_active:true,executive_role:'ceo',can_send_nudge:true,can_designate:true},{member_slot:2,display_name:'COO',role:'admin',is_active:true,executive_role:'coo',can_send_nudge:true,can_designate:true},{member_slot:3,display_name:'Team',role:'admin',is_active:true,executive_role:'none',can_send_nudge:false,can_designate:true}];
const elem=()=>({children:[],value:'',textContent:'',disabled:false,append(...v){this.children.push(...v);this.options=this.children},replaceChildren(){this.children=[]},setAttribute(){}});
const map=new Map(),$=id=>{if(!map.has(id))map.set(id,elem());return map.get(id)};
let rows=fixture,requests=[];
const context=vm.createContext({$: $,document:{createElement:elem},Option:function(label,value){this.textContent=label;this.value=value},executiveRows:[],executiveBusy:false,client:{rpc:async()=>({data:rows})},rpc:async(name,args)=>{requests.push([name,args]);rows=rows.map(m=>m.member_slot===args.p_member_slot?{...m,executive_role:args.p_executive_role,can_send_nudge:args.p_executive_role==='coo'}:m)},confirm:()=>true});
vm.runInContext(source,context);
(async()=>{
 await vm.runInContext('fetchExecutiveMatrix()',context);
 let data=$('executiveMatrixRows').children;assert.equal(data.length,3);
 assert.equal(data[0].children[2].textContent,'CEO');assert.equal(data[0].children[3].textContent,'Allowed');
 const selection=data[2].children[2].children[0],save=data[2].children[4].children[0];
 assert.equal(selection.value,'none');assert(save.disabled);selection.value='coo';selection.onchange();assert(!save.disabled);await save.onclick();
 assert.equal(requests[0][0],'orbit_set_executive_role');assert.equal(requests[0][1].p_member_slot,3);assert.equal(requests[0][1].p_executive_role,'coo');
 rows=rows.map(m=>({...m,can_designate:false}));await vm.runInContext('fetchExecutiveMatrix()',context);data=$('executiveMatrixRows').children;assert.equal(data[2].children[2].textContent,'COO');assert.equal(data[2].children[4].children.length,0);
 console.log('PASS: matrix renders, designation call targets selected slot, non-CEO is read-only.');
})().catch(e=>{console.error(e);process.exit(1)})
