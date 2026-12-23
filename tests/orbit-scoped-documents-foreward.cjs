const assert=require('node:assert/strict'),fs=require('node:fs');
const s=fs.readFileSync('orbit-scoped-registers.js','utf8').replaceAll('\\"','"'),f=fs.readFileSync('foreward.html','utf8');
for(const t of ['id="privateLibrary"','id="uploadDialog"','orbit_subsidiary_document_v1','orbit-subsidiary-library','upsert:false','application/octet-stream','download(v.objectPath)','URL.revokeObjectURL','c.generation!==epoch','Retry finalisation'])assert(s.includes(t),t);
assert(!s.includes('createSignedUrl'));assert(!s.includes('getPublicUrl'));
for(const t of ['foreward_subsidiary_open_activities_v1','p_subsidiary:sid','orbit_subsidiary_nudge_v1','data.executive_role===\'ceo\'','panel.isConnected'])assert(f.includes(t),t);
console.log('PASS private file UI, version download, scope checks, executive Nudge and stale-session guard');
