'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const src=fs.readFileSync(process.argv[2]||require('node:path').join(__dirname,'../orbit-library.js'),'utf8');
const code=src.replace(/\}\)\(\);\s*$/,"window.F18Test={load,latest,filtered,uploadVersion,mutate,workpack,form,passport,submit,cards,click};})();");
assert.notEqual(code,src);
async function run(scope,readOnly=false){
 const rows=[],reservations=new Map(),files=new Map(),calls=[];
 let rev=12,authorised=true,failFinalize=false,counter=0,taskId='activity-a';
 const user='owner-'+scope, activity={id:taskId,title:'Workpack A'};
 const nodes=new Map();const elem=id=>({id,innerHTML:'',textContent:'',querySelector:()=>null,querySelectorAll:()=>[],addEventListener(){},setAttribute(){},remove(){nodes.delete(id)}});
 for(const id of ['libMessage','libForm','libResults'])nodes.set(id,elem(id));
 const doc={getElementById:id=>nodes.get(id),createElement:tag=>({...elem(tag),click(){}})};
 const client={auth:{getUser:async()=>({data:{user:{id:user}}})},storage:{from(bucket){assert.equal(bucket,'orbit-subsidiary-library');return {upload:async(path,file,opts)=>{assert.equal(opts.upsert,false);assert(!files.has(path));files.set(path,file);return {data:{path}}},download:async path=>({data:files.get(path)})}}}};
 const rpc=async(name,a)=>{calls.push([name,a]);assert.equal(a.p_subsidiary,scope);
  if(name==='orbit_shared_ui_revision_v2')return {data:rev};
  if(name==='orbit_document_library_v1')return {data:structuredClone(rows)};
  if(a.p_revision!==rev)return {error:{message:'revision conflict'}};
  const d=rows.find(x=>x.id===a.p_document);
  if(name==='orbit_document_prepare_v2'){const id=a.p_document||'doc-'+(++counter),upload='up-'+(++counter),path=scope+'/'+id+'/'+upload;reservations.set(upload,{id,upload,path,...a});return {data:{subsidiary_id:scope,document_id:id,upload_id:upload,object_path:path}}}
  if(name==='orbit_subsidiary_document_v1'&&a.p_action==='finalize'){const r=reservations.get(a.p_upload);assert(files.has(r.path));if(failFinalize){failFinalize=false;return {error:{message:'temporary finalization error'}}}if(r.done)return {data:{document_id:r.id,revision:rev}};const target=d||{id:r.id,title:r.p_title,createdBy:'m1',ownerUid:user,visibility:r.p_visibility,createdAt:'2026-01-01',versions:[]};if(!d)rows.push(target);target.versions.push({id:r.upload,version:target.versions.length+1,filename:r.p_filename,size:r.p_size,notes:r.p_notes,objectPath:r.path,at:'2026-01-01'});r.done=true;return {data:{document_id:r.id,revision:++rev}}}
  if(name==='orbit_document_passport_v1'){Object.assign(d,a.p_fields);return {data:++rev}}
  if(name==='orbit_document_visibility_v1'){d.visibility=a.p_visibility;return {data:++rev}}
  if(name==='orbit_document_workpack_v1'){d.workpackLinks??=[];if(a.p_action==='link')d.workpackLinks.push({id:'link',activityId:a.p_activity,purpose:a.p_purpose,linkedByUid:user});else d.workpackLinks=[];return {data:++rev}}
  throw Error('Unexpected RPC '+name)
 };
 const context={window:{},document:doc,FormData:class{constructor(f){this.values=f.values}get(k){return this.values[k]??null}},confirm:()=>true,URL:{createObjectURL:()=> 'blob:fixture',revokeObjectURL(){}},setTimeout,console,structuredClone};
 vm.runInNewContext(code,context);const {OrbitLibrary,F18Test:t}=context.window;
 OrbitLibrary.init({scope,user,authorized:()=>authorised,writable:()=>!readOnly,client:()=>client,rpc,activities:()=>[activity],customers:()=>[],memberName:()=> 'Owner A',refresh:async()=>{}});
 // init clears nodes only if overlay exists; explicitly load.
 await t.load();
 if(readOnly){await assert.rejects(()=>t.uploadVersion(null,{name:'x',size:1},'','Denied'),/Finish workspace sync/);return;}
 const file={name:'first.txt',size:10},fields={title:'Document A',description:'Synthetic',category:'Report',domain:'General',project:'',customer_id:'',tags:'one, two',status:'Draft',review_date:'',visibility:'Private',file};
 const submit=(kind,id,values)=>{const form={dataset:{kind,id},values,querySelector:()=>({disabled:false})};return t.submit({target:{closest:()=>form},preventDefault(){}})};
 await submit('upload','',fields);assert.equal(rows.length,1);assert.equal(rows[0].visibility,'Private');assert.equal(rows[0].category,'Report');assert.equal(t.latest(rows[0].id).filename,'first.txt');const id=rows[0].id;
 await submit('edit',id,{...fields,title:'Updated',visibility:'Team'});assert.equal(rows[0].title,'Updated');assert.equal(rows[0].visibility,'Team');
 failFinalize=true;await submit('version',id,{notes:'second version',file:{name:'second.txt',size:8}});assert.match(nodes.get('libMessage').textContent,/retry finalization/);await submit('version',id,{notes:'second version',file:{name:'second.txt',size:8}});assert.equal(rows[0].versions.length,2);assert.equal(t.latest(id).version_no,2);
 await t.workpack(id,taskId,'link','Evidence');await t.load();t.passport(t.filtered()[0]);assert.match(nodes.get('libForm').innerHTML,/Version history/);assert.match(nodes.get('libForm').innerHTML,/Evidence/);assert.match(nodes.get('libForm').innerHTML,/second.txt/);
 await t.workpack(id,taskId,'unlink');await t.load();assert.equal(rows[0].workpackLinks.length,0);
 const v=t.latest(id);await t.click({target:{closest:()=>({dataset:{lib:'download',id:v.id}})}});
 t.cards();assert.match(nodes.get('libResults').innerHTML,/Updated/);assert.match(nodes.get('libResults').innerHTML,/Passport \/ versions/);
 assert.equal(calls.filter(x=>x[0]==='orbit_document_prepare_v2').length,2);assert.equal(calls.filter(x=>x[0]==='orbit_subsidiary_document_v1'&&x[1].p_action==='finalize').length,3);
 authorised=false;await assert.rejects(()=>t.load(),/Workspace changed/);
 console.log(scope+': upload, private-at-creation, passport, visibility, reserved retry, history, Workpack, download, workspace-change guards passed');
}
(async()=>{await run('nexpipo');await run('piponex');await run('observer',true);assert(!src.includes("from('orbit_documents')"));assert(!src.includes("from('orbit-library')"));console.log('F18 unit regression passed');})().catch(e=>{console.error(e);process.exit(1)})
