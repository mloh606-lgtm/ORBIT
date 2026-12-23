const assert=require('node:assert/strict'),fs=require('node:fs');
const s=fs.readFileSync('orbit-scoped-registers.js','utf8').replaceAll('\\"','"'),f=fs.readFileSync('foreward.html','utf8');
for(const t of ['meetingAgenda','projects','privateFiles','id="registerDialog"','orbit_subsidiary_register_v1','p_revision:l.revision','p_subsidiary:l.sid','registerLease','editing this record','projectId','url.protocol===\'https:\'','noopener noreferrer','textContent=a.title'])assert(s.includes(t),t);
assert(f.includes('switchNav.workspace(item.subsidiary_id)'));
console.log('PASS scoped operational register UI and FOREWARD authorised workspace navigation');
