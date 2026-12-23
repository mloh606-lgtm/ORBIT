const assert=require('node:assert/strict'),fs=require('node:fs');
const s=fs.readFileSync('workspaces.html','utf8'),f=fs.readFileSync('foreward.html','utf8');
for(const t of ['id="viewAgenda"','id="viewProjects"','id="viewDocuments"','id="registerDialog"','orbit_subsidiary_register_v1','p_revision:l.revision','p_subsidiary:l.sid','registerLease','editing this record','projectId','url.protocol===\'https:\'','noopener noreferrer','textContent=a.title'])assert(s.includes(t),t);
assert(f.includes('switchNav.workspace(item.subsidiary_id)'));
console.log('PASS scoped operational register UI and FOREWARD authorised workspace navigation');
