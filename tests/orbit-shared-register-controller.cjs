'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
class Element {
 constructor(tag='div'){this.tagName=tag.toUpperCase();this.children=[];this.hidden=false;this.open=false;this.value='';this.style={};this.classList={toggle(){}};this.events={};this.disabled=false}
 append(...els){this.children.push(...els)} replaceChildren(...els){this.children=els} setAttribute(){} addEventListener(n,f){this.events[n]=f}
 showModal(){this.open=true}close(){this.open=false}remove(){this.removed=true}reset(){}click(){}
 attachShadow(){const root=new Element('shadow');this.shadow=root;return root}
 set innerHTML(s){this.children=[];for(const m of s.matchAll(/<([a-z]+)[^>]*\bid="([^"]+)"/g)){const e=new Element(m[1]);e.id=m[2];this.append(e)}}
 getElementById(id){if(this.id===id)return this;for(const c of this.children){const found=c.getElementById?.(id);if(found)return found}return null}
}
const document={body:new Element('body'),createElement:t=>new Element(t)};
let timer=0;const context={window:{},document,confirm:()=>true,crypto:{randomUUID:()=>String(++timer)},setInterval:()=>++timer,clearInterval:()=>{},setTimeout:()=>{},URL,Intl,Date};
vm.runInNewContext(fs.readFileSync('orbit-scoped-registers.js','utf8'),context);const ui=context.window.ORBIT_SCOPED_REGISTERS;
const sid='active-tenant',scope={status:'active',subsidiary_id:sid,name:'PipoNex Ops',persona:'admin',member_slot:8};
let authorised=true,rev=1,calls=[],refreshes=0,records=[],resultSid=sid;
const options={scope,client:{},authorized:()=>authorised,read:async()=>({subsidiary_id:resultSid,revision:rev,persona:'admin',member_slot:8,roster:[{member_slot:8,display_name:'Member Eight'}],payload:{members:[{id:'m8',name:'Old label'}],meetingAgenda:records,projects:[],documentReferences:[],privateDocuments:[],activities:[]}}),refresh:async()=>{refreshes++},rpc:async(name,args)=>{calls.push([name,args]);assert.equal(args.p_subsidiary,sid);assert.equal(name,'orbit_subsidiary_register_v1');if(args.p_action==='create'){assert.equal(args.p_revision,rev);records=[{id:'new',title:args.p_fields.title,date:args.p_fields.date}];rev++;return {data:{subsidiary_id:sid}}}throw Error('Unexpected RPC')}};
(async()=>{
 assert.equal(await ui.open('projects',{...options,scope:{...scope,status:'draft'}}),false);
 assert.equal(await ui.open('unknown',options),false);
 assert.equal(await ui.open('meetingAgenda',options),true);
 const root=document.body.children.at(-1).children[0].shadow;assert.match(root.getElementById('scopeTitle').textContent,/PipoNex Ops/);assert.equal(root.getElementById('registerAdd').hidden,false);
 await root.getElementById('registerAdd').onclick();assert(root.getElementById('registerDialog').open);
 root.getElementById('reg-title').value='Fixture topic';root.getElementById('reg-date').value='2026-12-23';
 root.getElementById('registerForm').onsubmit({preventDefault(){}});
 await new Promise(r=>setImmediate(r));assert.equal(calls.length,1);assert.equal(calls[0][1].p_collection,'meetingAgenda');assert.equal(records[0].title,'Fixture topic');assert(refreshes>=2);assert(!root.getElementById('registerDialog').open);
 assert.equal(ui.close(),true);
 resultSid='foreign';await ui.open('meetingAgenda',options);const foreign=document.body.children.at(-1).children[0].shadow;assert.match(foreign.getElementById('status').textContent,/unavailable/);assert.equal(foreign.getElementById('registerAdd').hidden,true);assert.equal(calls.length,1);ui.close(true);
 resultSid=sid;await ui.open('meetingAgenda',options);const revoked=document.body.children.at(-1).children[0].shadow;authorised=false;await revoked.getElementById('registerAdd').onclick();assert(!revoked.getElementById('registerDialog').open);assert.equal(calls.length,1);ui.close(true);
 console.log('PASS shared register controller: draft/unknown denial, create and refresh, foreign response denial, revoked access denial and modal cleanup');
})().catch(e=>{console.error(e);process.exit(1)});
