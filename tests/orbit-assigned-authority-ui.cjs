'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const html=fs.readFileSync('admin.html','utf8');
const source=html.slice(html.indexOf(' const authorityKeys='),html.indexOf(' async function loadAuthority(){'));
const fixture=[{subsidiary_id:'n',subsidiary_name:'NexPipo',display_name:'Member A',email:'a@example.test',persona:'admin',editable:true,verified:true,authorities:{foreward:true,nudge_override:false}},
{subsidiary_id:'p',subsidiary_name:'PipoNex Ops',display_name:'Member A',email:'a@example.test',persona:'admin',editable:false,verified:true,authorities:{}}];
const calls=[],elem=()=>({children:[],textContent:'',value:'',rows:[],append(x){this.children.push(x)},setAttribute(){},replaceChildren(){this.rows=[]},insertRow(){const r=elem();r.insertCell=()=>{const c=elem();r.children.push(c);return c};this.rows.push(r);return r}});
const map=new Map(),$=id=>{if(!map.has(id))map.set(id,elem());return map.get(id)};
const ctx=vm.createContext({$,document:{createElement:elem},fixture,client:{rpc:async(...args)=>{calls.push(args);return {data:{saved:true}}}}});
vm.runInContext(source+';authorityRows=fixture;renderAuthority()',ctx);
(async()=>{const rows=$('authorityRows').rows;assert.equal(rows.length,2);const first=rows[0].children.slice(2).map(c=>c.children[0]);assert.deepEqual(first.map(x=>x.checked),[true,false,false,false]);assert(rows[1].children.slice(2).every(c=>c.children[0].disabled));first[2].checked=true;await first[2].onchange();assert.equal(calls.length,1);assert.equal(calls[0][0],'orbit_assigned_authority_v1');assert.equal(calls[0][1].p_subsidiary,'n');assert.equal(calls[0][1].p_authority,'nudge_override');assert.equal(calls[0][1].p_expected,false);assert.equal(calls[0][1].p_enabled,true);assert.equal(fixture[1].authorities.nudge_override,undefined);$('authorityScope').value='p';vm.runInContext('renderAuthority()',ctx);assert.equal($('authorityRows').rows.length,1);console.log('PASS authority switches, per-subsidiary scope, read-only row and expected-state payload');})().catch(e=>{console.error(e);process.exit(1)});
