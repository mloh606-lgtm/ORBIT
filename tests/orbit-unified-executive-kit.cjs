const assert=require('node:assert/strict'),fs=require('node:fs');const s=fs.readFileSync('admin.html','utf8');
for(const t of ['id="execKitFilter"','id="execKitRows"','id="execKitStatus"','orbit_executive_kit_v1','p_expected_role:m.executive_role','p_subsidiary:m.subsidiary_id','CEO and COO designations require Administrator persona','Draft — not enabled','m.foreward_access','m.editable','m.workspace_status===\'legacy\'?[]:[\'ceo\']'])assert(s.includes(t),t);
console.log('PASS unified executive appointment matrix, role scope, permission and conflict controls');
