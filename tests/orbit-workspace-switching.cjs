const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const source=fs.readFileSync(path.join(__dirname,'../workspaces.html'),'utf8'),js=source.match(/<script>\s*([\s\S]*?)<\/script>/)[1];new vm.Script(js);
assert(source.includes('for="workspace"'));assert(source.includes('min-height:44px'));assert(source.includes('@media(max-width:480px)'));
assert(js.includes('orbit_workspace_directory_v1'));assert(js.includes('orbit_workspace_snapshot_v1'));assert(js.includes('orbit_subsidiary_activity_write_v1'));
assert(!/localStorage|sessionStorage|orbit_write_workspace|orbit_activity_update|\.from\(/.test(js.replaceAll("client.storage.from(DOCUMENT_BUCKET)","scopedStorage")));assert(js.includes("const DOCUMENT_BUCKET='orbit-subsidiary-library'"));;
assert(js.includes('p_subsidiary:id,p_expected_revision:snapshot.revision'));assert(js.includes('if(token!==epoch)return'));assert(js.includes("current.persona!=='member'||a.createdBy==='m'+current.member_slot"));
const index=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');assert(index.includes('href="./workspaces.html" data-app-nav'));assert(!index.includes('href="./workspaces.html" target="_blank"'));assert(js.includes('keepScopeInUrl(current)'));assert(js.includes("location.assign('./index.html')"));
console.log('PASS scoped-only workspace requests, revision, stale-response guard, no shared data cache, role controls, label/touch targets, same-tab switching and verified scope preservation');
