const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const root=path.resolve(__dirname,'..'),read=p=>fs.readFileSync(path.join(root,p),'utf8');
const w=read('workspaces.html'),a=read('admin.html'),sql=read('supabase/migrations/20261223070355_orbit_subsidiary_activity_lifecycle.sql'),kit=read('supabase/migrations/20261223070528_orbit_super_admin_setup_kit.sql');
for(const name of ['orbit_subsidiary_activity_lease_v1','orbit_subsidiary_activity_lifecycle_v1','crypto.randomUUID()','30000','p_expected_revision:snapshot.revision','is editing this activity','closeEdit(false)'])assert(w.includes(name),name);
for(const name of ['setupTarget','setupStep','setupSave','setupNext','setupBind','orbit_subsidiary_setup_v1','setupDisplayedStep','Activation remains blocked.'])assert(a.includes(name),name);
assert(sql.includes('PRIMARY KEY(subsidiary_id,activity_id)'));assert(sql.includes('REVOKE ALL ON FUNCTION orbit_tenant_internal.write_activity_base'));assert(!sql.includes('UPDATE public.orbit_workspace'));
assert(kit.includes("'activation_allowed',false"));assert(kit.includes("s.status='draft'"));assert(kit.includes('u.id=auth.uid()'));assert(kit.includes('AND revision=p_revision'));
for(const page of [w,a])for(const m of page.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi))if(!/\bsrc\s*=/.test(m[1])&&m[2].trim())new vm.Script(m[2]);
console.log('PASS Phase 2C/2D source wiring, leased lifecycle RPCs, named conflict, setup controls, CAS, fail-closed activation and syntax');
