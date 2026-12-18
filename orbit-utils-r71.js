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
window.ORBIT_UTILS=Object.freeze({localDate,localDateTime,dateObj,shiftDays,monthDelta,niceDate,html,uid});
})();
