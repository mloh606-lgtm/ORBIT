/* Browser-independent interaction regression. Run: node tests/attention-ui.test.cjs */
const assert=require('node:assert/strict'), fs=require('node:fs'), vm=require('node:vm'),crypto=require('node:crypto');
class Element{
 constructor(tag){this.tagName=tag;this.children=[];this.dataset={};this.attributes={};this.listeners={};this.textContent='';this.value='';this.disabled=false;this.open=false}
 append(...nodes){for(const n of nodes){n.parent=this;this.children.push(n)}} prepend(...nodes){for(const n of nodes)n.parent=this;this.children.unshift(...nodes)}
 replaceChildren(...nodes){this.children=[];this.append(...nodes)} remove(){if(this.parent)this.parent.children=this.parent.children.filter(n=>n!==this)}
 setAttribute(k,v){this.attributes[k]=v} addEventListener(k,v){this.listeners[k]=v}
 showModal(){this.open=true} close(){this.open=false;this.listeners.close?.()} focus(){this.focused=true}
 querySelectorAll(tag){return walk(this).filter(n=>n.tagName===tag)} async click(){if(!this.disabled)await this.listeners.click?.()}
}
function walk(n){return [n,...n.children.flatMap(walk)]}
const body=new Element('body'),head=new Element('head'),document={body,head,createElement:t=>new Element(t),getElementById:id=>[...walk(body),...walk(head)].find(x=>x.id===id)};
const window={},Option=class extends Element{constructor(text,value){super('option');this.textContent=text;this.value=value}};
const source=process.argv[2]||require('node:path').join(__dirname,'../orbit-attention-v1.js');
vm.runInNewContext(fs.readFileSync(source,'utf8'),{document,window,Option,crypto:{randomUUID:crypto.randomUUID},Date});
const ui=window.ORBIT_ATTENTION,find=(tag,text)=>walk(body).find(x=>x.tagName===tag&&(text===undefined||x.textContent===text)),all=tag=>walk(body).filter(x=>x.tagName===tag),has=text=>walk(body).some(x=>x.textContent===text);
(async()=>{
 let rows=[],calls=[],active=true;
 await ui.openRaise({activity:{id:'a',title:'Original activity'},isCurrent:()=>active,rpc:async(action,id,fields)=>{calls.push(action);if(action==='submit'){rows=[{id,attention_activity_id:'a',title:'Original activity',description:fields.message,attention_reason:fields.reason,attention_recipient_name:'Executive',attention_sender_name:'Staff',sent:true,created_at:new Date().toISOString(),subsidiary_id:'s',version:0}];return{id}}return{recipients:[{id:'x',name:'Executive',level:'L1'}],records:rows}}});
 await find('button','Raise for Attention').click();assert(has('Choose the recipient and reason, and enter a message.'));assert.deepEqual(calls,['list']);
 all('select')[0].value='x';all('select')[1].value='decision';find('textarea').value='Please approve.';await find('button','Raise for Attention').click();assert(has('Sent to the assigned authority. Activity unchanged.'));assert(has('Attention history'));assert.equal(rows.length,1);
 ui.close();assert.equal(find('dialog'),undefined);
 const live=()=>active,refresh=async()=>rows.filter(r=>!r.attention_resolved_at),history=async()=>rows.filter(r=>r.attention_resolved_at);
 let opened=false;
 ui.openInbox({records:rows,refresh,history,isCurrent:live,openActivity:()=>{opened=true},mutate:async(r,action,response)=>{r.version++;if(action==='acknowledge')r.attention_acknowledged_at=new Date().toISOString();else{r.attention_resolved_at=new Date().toISOString();r.attention_response=response}return{version:r.version}}});
 assert(has('1 open · 1 unread'));assert(ui.flag(rows,'s','a',()=>{}));assert.equal(ui.flag(rows,'other','a',()=>{}),null);await find('button','Open original activity').click();assert(opened);
 await find('button','Resolve & reply').click();assert(has('Enter a response.'));
 await find('button','Acknowledge').click();assert(has('1 open · 0 unread'));assert(has('Acknowledged.'));
 find('textarea').value='Approved';await find('button','Resolve & reply').click();assert(has('Resolved and response sent.'));assert(has('No open attention requests.'));assert.equal(ui.flag(rows,'s','a',()=>{}),null);
 await find('button','Resolved history').click();assert(has('1 resolved'));assert(has('Response: Approved'));assert.equal(find('button','Resolve & reply'),undefined);await find('button','Open requests').click();assert(has('No open attention requests.'));
 ui.close();await ui.openRaise({activity:{id:'a',title:'Original activity'},isCurrent:live,canSubmit:false,rpc:async()=>({records:rows,recipients:[]})});assert(has('Response: Approved'));assert.equal(find('button','Raise for Attention'),undefined);
 ui.close();await ui.openRaise({activity:{id:'a',title:'Original activity'},isCurrent:live,rpc:async()=>({records:[],recipients:[]})});assert(has('No other assigned authority is available in this subsidiary.'));ui.close();
 let finish;const pending=ui.openRaise({activity:{id:'a'},isCurrent:live,rpc:()=>new Promise(resolve=>{finish=resolve})});active=false;ui.close();finish({records:[],recipients:[]});await pending;assert.equal(find('dialog'),undefined);
 console.log('PASS: submit, required fields, sender history, acknowledgement, resolution, recipient history, card flag isolation, closed activity history, no authority, stale session');
})().catch(e=>{console.error(e);process.exitCode=1});
