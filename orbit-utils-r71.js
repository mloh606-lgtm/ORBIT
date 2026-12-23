/* ORBIT R7.1 shared utilities — extracted without changing function bodies. */
(()=>{'use strict';
function localDate(d){return d.getFullYear()+'-'+String(d.getMonth()+1).padStart(2,'0')+'-'+String(d.getDate()).padStart(2,'0')}
function localDateTime(d){return localDate(d)+'T'+String(d.getHours()).padStart(2,'0')+':'+String(d.getMinutes()).padStart(2,'0')+':'+String(d.getSeconds()).padStart(2,'0')}
function dateObj(s){const [y,m,d]=String(s).split('-').map(Number);return new Date(y,m-1,d||1)}
function shiftDays(s,n){const d=dateObj(s);d.setDate(d.getDate()+n);return localDate(d)}
function monthDelta(s,n){const d=dateObj(s+'-01');d.setMonth(d.getMonth()+n);return localDate(d).slice(0,7)}
function niceDate(s,opts){try{return dateObj(s).toLocaleDateString('en-MY',opts||{day:'numeric',month:'short',year:'numeric'})}catch{return s}}
function html(s){return String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))}
function uid(){return 'id_'+Date.now().toString(36)+'_'+Math.random().toString(36).slice(2,9)}
const validId=id=>typeof id==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
const workspace=id=>validId(id)?'./workspaces.html?subsidiary='+encodeURIComponent(id):'./workspaces.html';
const foreward=(id,eligible=false)=>validId(id)?'./foreward.html?return_workspace='+encodeURIComponent(id)+(eligible?'&subsidiary='+encodeURIComponent(id):''):'./foreward.html';
const returnTarget=(search,group,legacyAuthorized)=>{
 const query=new URLSearchParams(search||''),back=query.get('return_workspace'),requested=query.get('subsidiary');
 if(validId(back))return workspace(back); // destination validates membership independently
 const rows=Array.isArray(group)?group:[];
 const match=rows.find(r=>validId(requested)&&r.subsidiary_id===requested);
 if(match)return match.status==='legacy'?'./index.html':workspace(match.subsidiary_id);
 if(legacyAuthorized)return './index.html';
 return rows.length===1&&rows[0].status==='active'?workspace(rows[0].subsidiary_id):workspace();
};
window.ORBIT_APP_NAV=Object.freeze({validId,workspace,foreward,returnTarget});
window.ORBIT_UTILS=Object.freeze({localDate,localDateTime,dateObj,shiftDays,monthDelta,niceDate,html,uid});
})();
