const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const root=path.resolve(__dirname,'..'),w=fs.readFileSync(path.join(root,'workspaces.html'),'utf8');
for(const s of ['orbit_subsidiary_choreography_v1','orbit_subsidiary_nudge_v1','p_ids:queueDraft','p_person:\'m\'+current.member_slot','Save order','nudge_ack:','CEO override','24-hour guard','queueRank'])assert(w.includes(s),s);
const sql=fs.readFileSync(path.join(root,'supabase/migrations/20261223071145_orbit_subsidiary_choreography_nudge.sql'),'utf8');
assert(sql.includes('Queue must contain exactly the eligible activities'));assert(sql.includes("exec_role NOT IN ('ceo','coo')"));assert(sql.includes("p_mode='ceo_override' AND exec_role<>'ceo'"));assert(!sql.includes('UPDATE public.orbit_workspace'));
console.log('PASS scoped personal ordering and executive Nudge source wiring');
