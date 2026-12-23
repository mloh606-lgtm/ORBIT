// Real authenticated object upload/download acceptance. DISPOSABLE STAGING ONLY.
// Never run against the live ORBIT project. The test intentionally leaves its
// two version records and files in the disposable fixture for operator inspection.
'use strict';
const assert=require('node:assert/strict'),{randomBytes,createHash}=require('node:crypto');
const PROD='eqjhqcculoejgsfkosyo',BUCKET='orbit-subsidiary-library';
const env=k=>{const v=process.env[k];if(!v)throw Error('Missing '+k);return v};
function stageConfig(){
 assert.equal(env('ORBIT_QA_CONFIRM'),'DISPOSABLE-STAGING','Explicit disposable staging acknowledgement required');
 const url=new URL(env('ORBIT_QA_URL'));
 assert(!url.href.toLowerCase().includes(PROD),'Production ORBIT is forbidden');
 assert(!url.username&&!url.password&&!url.search&&!url.hash&&url.pathname==='/', 'Use the root API URL');
 const local=['localhost','127.0.0.1','[::1]'].includes(url.hostname),hosted=/^[a-z0-9]+\.supabase\.co$/.test(url.hostname);
 assert(local||(hosted&&url.protocol==='https:'),'Use a dedicated Supabase staging host or local Supabase');
 if(hosted)assert.equal(url.hostname.split('.')[0],env('ORBIT_QA_PROJECT_REF'),'Staging project reference mismatch');
 const key=env('ORBIT_QA_PUBLISHABLE_KEY');
 if(!key.startsWith('sb_publishable_')){
  const claims=JSON.parse(Buffer.from(key.split('.')[1]||'','base64url').toString());
  assert.equal(claims.role,'anon','Only a publishable or anon client key is permitted');
  assert(claims.ref!==PROD,'Production key is forbidden');
  if(hosted)assert.equal(claims.ref,url.hostname.split('.')[0],'Key/project reference mismatch');
 }
 return {url:url.origin,key,workspace:env('ORBIT_QA_WORKSPACE_ID')};
}
const checked=async(result,action)=>{const {data,error}=await result;if(error)throw Error(action+' failed ('+(error.code||error.statusCode||'unknown')+')');return data};
const rpc=(client,name,args={})=>checked(client.rpc(name,args),name);
async function rpcDenied(client,name,args,codes){const {error}=await client.rpc(name,args);assert(error&&codes.includes(error.code),name+' must return the expected database denial');}
async function objectDenied(operation,label){const {error}=await operation;assert(error&&[400,401,403,404,409].includes(Number(error.statusCode??error.status)),label+' must be rejected by Storage, not merely fail to connect');}
const sha=b=>createHash('sha256').update(b).digest('hex');
(async()=>{
 const cfg=stageConfig(),{createClient}=require('@supabase/supabase-js');
 async function login(role){
  const c=createClient(cfg.url,cfg.key,{auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}});
  await checked(c.auth.signInWithPassword({email:env('ORBIT_QA_'+role+'_EMAIL'),password:env('ORBIT_QA_'+role+'_PASSWORD')}),'Sign in '+role);
  const data=await checked(c.auth.getUser(),'Verify '+role);assert(data.user?.id,'Verified user missing');
  return {client:c,userId:data.user.id,workspaces:await rpc(c,'orbit_workspace_directory_v1')};
 }
 const writer=await login('WRITER'),observer=await login('OBSERVER'),outsider=await login('OUTSIDER');
 assert.equal(new Set([writer.userId,observer.userId,outsider.userId]).size,3,'Distinct staging identities required');
 const own=writer.workspaces.find(s=>s.subsidiary_id===cfg.workspace),obs=observer.workspaces.find(s=>s.subsidiary_id===cfg.workspace);
 assert(own?.status==='active'&&own.persona==='admin'&&/^QA\b/i.test(own.name),'Use an active disposable QA workspace, not a real subsidiary');
 assert(obs?.persona==='observer','Observer fixture required');
 assert(!outsider.workspaces.some(s=>s.subsidiary_id===cfg.workspace),'Outsider must not belong to QA workspace');
 const snapshot=()=>rpc(writer.client,'orbit_workspace_snapshot_v1',{p_subsidiary:cfg.workspace});
 const title='QA private files '+Date.now();
 const initial=await snapshot();assert.equal(initial.subsidiary_id,cfg.workspace);
 const args=(rev,action,document,upload,filename,size)=>({p_subsidiary:cfg.workspace,p_revision:rev,p_action:action,p_document:document,p_upload:upload,p_title:action==='prepare'?title:null,p_filename:filename,p_size:size,p_notes:action==='prepare'?'Synthetic staging bytes':null});
 await rpcDenied(observer.client,'orbit_subsidiary_document_v1',args(initial.revision,'prepare',null,null,'blocked.bin',12),['42501']);
 let docId=null,previous=null;const recorded=[];
 for(let i=1;i<=2;i++){
  const current=await snapshot(),bytes=randomBytes(32+i),filename='fixture-v'+i+'.bin';
  const prepare=args(current.revision,'prepare',docId,null,filename,bytes.length);
  const reservation=await rpc(writer.client,'orbit_subsidiary_document_v1',prepare);
  assert.equal(reservation.subsidiary_id,cfg.workspace);assert.equal(reservation.version_no,i);
  if(docId)assert.equal(reservation.document_id,docId);docId=reservation.document_id;
  const objectPath=reservation.object_path,finalize=args(current.revision,'finalize',docId,reservation.upload_id,null,null);
  assert(objectPath.startsWith(cfg.workspace+'/'+docId+'/'),'Reserved path scope mismatch');
  if(previous)assert.notEqual(objectPath,previous);
  previous=objectPath;
  await rpcDenied(writer.client,'orbit_subsidiary_document_v1',finalize,['22023']); // no bytes yet
  await objectDenied(outsider.client.storage.from(BUCKET).upload(objectPath,bytes,{contentType:'application/octet-stream',upsert:false}),'Foreign upload');
  await checked(writer.client.storage.from(BUCKET).upload(objectPath,bytes,{contentType:'application/octet-stream',upsert:false}),'Upload actual bytes');
  await objectDenied(writer.client.storage.from(BUCKET).download(objectPath),'Unfinalized read');
  await objectDenied(observer.client.storage.from(BUCKET).download(objectPath),'Unfinalized observer read');
  const finalized=await rpc(writer.client,'orbit_subsidiary_document_v1',finalize);
  assert.equal(finalized.subsidiary_id,cfg.workspace);
  const repeat=await rpc(writer.client,'orbit_subsidiary_document_v1',finalize);
  assert.equal(repeat.revision,finalized.revision,'Finalize retry must not duplicate a version');
  for(const [label,client] of [['Writer',writer.client],['Observer',observer.client]]){
   const blob=await checked(client.storage.from(BUCKET).download(objectPath),label+' download');
   assert.equal(sha(Buffer.from(await blob.arrayBuffer())),sha(bytes),label+' byte hash mismatch');
  }
  await objectDenied(outsider.client.storage.from(BUCKET).download(objectPath),'Foreign download');
  await objectDenied(writer.client.storage.from(BUCKET).upload(objectPath,bytes,{contentType:'application/octet-stream',upsert:true}),'Immutable version overwrite');
  recorded.push({path:objectPath,size:bytes.length,hash:sha(bytes)});
 }
 const final=await snapshot(),doc=final.payload.privateDocuments.find(d=>d.id===docId);
 assert.equal(doc.versions.length,2);assert.deepEqual(doc.versions.map(v=>v.version),[1,2]);
 assert.deepEqual(doc.versions.map(v=>v.objectPath),recorded.map(v=>v.path));
 await rpcDenied(writer.client,'orbit_subsidiary_document_v1',args(initial.revision,'prepare',docId,null,'stale.bin',12),['40001']);
 console.log('PASS: two real private file versions; bytes match for writer and observer; unfinalized reads, foreign upload/download, overwrite and stale revision denied. No production changes.');
 console.log('Disposable QA document remains available for inspection:',docId);
})().catch(e=>{console.error('QA failed:',e.message);process.exitCode=1});
