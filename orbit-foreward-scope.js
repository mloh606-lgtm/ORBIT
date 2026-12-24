/* First-page company scope. One preloaded snapshot; no request on swipe. */
(function(){
'use strict';
const key=x=>String(x?.subsidiary_id||'');
const number=v=>Number.isFinite(Number(v))&&v!=null?String(Number(v)):'—';
function make(tag,cls,text){const n=document.createElement(tag);if(cls)n.className=cls;if(text!=null)n.textContent=text;return n}
function create(root,{onSelect=()=>{},preferred=()=>null}={}){
 const stage=root.querySelector('[data-scope-stage]'),name=root.querySelector('[data-scope-name]'),position=root.querySelector('[data-scope-position]'),prev=root.querySelector('[data-scope-prev]'),next=root.querySelector('[data-scope-next]');
 let rows=[],selected=null,animating=false,epoch=0,animation=null;
 const find=id=>rows.find(r=>key(r)===id);
 const selectedRow=()=>find(selected)||null;
 function card(r){const box=make('article','foreward-scope-face');box.append(make('p','foreward-scope-eyebrow','Executive brief'),make('h2','foreward-scope-title',r.name||'Workspace'),make('p','foreward-scope-caption',number(r.blocked_activities)+' blocked · '+number(r.overdue_activities)+' overdue'));const stats=make('div','foreward-scope-stats');for(const [label,value] of [['Need attention',r.attention_activities],['Open activities',r.open_activities],['Total activities',r.activities],['In-tray',r.awaiting_organisation]]){const cell=make('div','foreward-scope-stat');cell.append(make('strong','',number(value)),make('span','',label));stats.append(cell)}box.append(stats);return box}
 function controls(){const r=selectedRow(),index=rows.findIndex(x=>key(x)===selected);name.textContent=r?.name||'';position.textContent=rows.length>1?(index+1)+' / '+rows.length:'';prev.disabled=next.disabled=rows.length<2||animating;prev.hidden=next.hidden=rows.length<2;root.hidden=!r;root.setAttribute('aria-busy',String(animating))}
 function settle(r,changed){selected=key(r);stage.replaceChildren(card(r));stage.style.height='';animating=false;controls();onSelect(r,changed)}
 function cancel(){++epoch;animation?.cancel();animation=null;animating=false;stage.style.height=''}
 function setRows(data){const incoming=Array.isArray(data)?data.filter(r=>r&&key(r)&&['active','legacy'].includes(r.status)&&['ceo','coo'].includes(r.executive_role)):[];const unique=[...new Map(incoming.map(r=>[key(r),r])).values()];const prior=selected;if(JSON.stringify(rows)===JSON.stringify(unique)&&find(prior)){onSelect(find(prior),false);return}cancel();rows=unique;const r=find(prior)||find(preferred())||rows.find(x=>x.status==='legacy')||rows[0];if(!r){clear();return}settle(r,prior!==key(r))}
 function clear(){cancel();rows=[];selected=null;stage.replaceChildren();controls()}
 function rotate(delta){if(animating||rows.length<2||![-1,1].includes(delta))return false;const i=rows.findIndex(r=>key(r)===selected),r=rows[(i+delta+rows.length)%rows.length],old=selectedRow();if(!old||!r)return false;
 const reduce=typeof matchMedia==='function'&&matchMedia('(prefers-reduced-motion: reduce)').matches;const width=stage.clientWidth;if(reduce||!width||typeof stage.animate!=='function'){settle(r,true);return true}
 const g=++epoch,half=width/2;animating=true;controls();const ring=make('div','foreward-scope-ring'),front=card(old),side=card(r);front.style.transform='translateZ('+half+'px)';side.style.transform='rotateY('+(delta*90)+'deg) translateZ('+half+'px)';ring.append(front,side);stage.style.height=stage.getBoundingClientRect().height+'px';stage.replaceChildren(ring);ring.style.transform='translateZ('+(-half)+'px) rotateY(0deg)';
 animation=ring.animate([{transform:'translateZ('+(-half)+'px) rotateY(0deg)'},{transform:'translateZ('+(-half)+'px) rotateY('+(-delta*90)+'deg)'}],{duration:340,easing:'cubic-bezier(.25,.7,.25,1)',fill:'forwards'});animation.finished.then(()=>{if(g===epoch){animation=null;settle(r,true)}}).catch(()=>{});return true
 }
 prev.addEventListener('click',()=>rotate(-1));next.addEventListener('click',()=>rotate(1));root.addEventListener('keydown',e=>{if(e.target!==root&&e.target!==prev&&e.target!==next)return;if(e.key==='ArrowLeft'||e.key==='ArrowRight'){e.preventDefault();rotate(e.key==='ArrowLeft'?-1:1)}});
 function bindSwipe(surface){let start=null;surface.addEventListener('pointerdown',e=>{if(e.isPrimary===false||e.pointerType==='mouse'||e.target.closest('button,a,input,textarea,select,dialog,[data-no-scope-swipe]'))return;start={id:e.pointerId,x:e.clientX,y:e.clientY}});surface.addEventListener('pointercancel',()=>{start=null});surface.addEventListener('pointerup',e=>{if(!start||start.id!==e.pointerId)return;const dx=e.clientX-start.x,dy=e.clientY-start.y;start=null;if(Math.abs(dx)>=60&&Math.abs(dx)>Math.abs(dy)*1.5)rotate(dx<0?1:-1)});}
 bindSwipe(stage);return {setRows,rotate,clear,selected:selectedRow,bindSwipe}
}
window.ORBIT_FOREWARD_SCOPE={create};
})();
