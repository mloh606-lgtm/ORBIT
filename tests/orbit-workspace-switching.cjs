const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const chooser=fs.readFileSync('workspaces.html','utf8'),index=fs.readFileSync('index.html','utf8'),reg=fs.readFileSync('orbit-scoped-registers.js','utf8');
new vm.Script(chooser.match(/<script>\s*([\s\S]*?)<\/script>/)[1]);new vm.Script(reg);
for(const t of ['for="workspace"','min-height:44px','@media(max-width:480px)','orbit_workspace_directory_v1','if(token!==epoch)return','allowed.find(a=>a.subsidiary_id===requested)','location.replace(target(a))'])assert(chooser.includes(t),t);
for(const t of ['orbit_workspace_snapshot_v1','orbit_subsidiary_activity_write_v1','calendarForm','activityForm','id="pilot"','localStorage','sessionStorage'])assert(!chooser.includes(t),t);
for(const t of ['orbit_shared_ui_context_v2','orbit_shared_ui_revision_v2','row?.subsidiary_id!==selectedScope.subsidiary_id','orbit-scoped-registers.js','ORBIT_SCOPED_REGISTERS.open','href="./workspaces.html" data-app-nav'])assert(index.includes(t),t);
for(const t of ['args.p_subsidiary!==current.subsidiary_id','row.subsidiary_id!==id','options.authorized()','current.persona!==','p_revision:l.revision'])assert(reg.includes(t),t);
assert(!reg.includes('createClient')&&!reg.includes('orbit_subsidiary_activity_write_v1'));
console.log('PASS chooser-only old route, shared workspace navigation, explicit scoped registers and stale response guards');
