const {chromium}=require('playwright');
const assert=require('node:assert/strict');
(async()=>{
 const b=await chromium.launch({args:['--no-sandbox']});
 for(const [label,viewport] of [['desktop',{width:1440,height:900}],['mobile',{width:390,height:844}]]){
  const p=await b.newPage({viewport,acceptDownloads:true});
  const errors=[];p.on('pageerror',e=>errors.push(e.message));
  await p.setContent('<html><body></body></html>');await p.addStyleTag({path:require('node:path').join(__dirname,'../orbit-library.css')});await p.addScriptTag({path:require('node:path').join(__dirname,'../orbit-library.js')});
  await p.evaluate(()=>{
    const scope='scope-a', user='owner-a';let revision=4,rows=[],active=true,write=true,failFinalize=false,counter=0;const calls=[],files={},reservations={};
    const cmd=(name,a)=>{calls.push([name,a]);if(a.p_subsidiary!==scope)throw Error('scope mismatch');if(name==='orbit_shared_ui_revision_v2')return {data:revision};if(name==='orbit_document_library_v1')return {data:structuredClone(rows)};if(a.p_revision!==revision) return {error:{message:'revision conflict'}};const d=rows.find(x=>x.id===a.p_document);
      if(name==='orbit_document_prepare_v2'){const id=a.p_document||'doc-'+(++counter),up='up-'+(++counter),path=scope+'/'+id+'/'+up;reservations[up]={id,up,path,title:a.p_title,filename:a.p_filename,size:a.p_size,notes:a.p_notes,visibility:a.p_visibility};return {data:{subsidiary_id:scope,document_id:id,upload_id:up,object_path:path}}}
      if(name==='orbit_subsidiary_document_v1'){
        const r=reservations[a.p_upload];if(failFinalize){failFinalize=false;return {error:{message:'temporary finalization failure'}}}if(!files[r.path])throw Error('missing upload');if(r.done)return {data:{document_id:r.id,revision}};const target=d||{id:r.id,title:r.title,createdBy:'m1',ownerUid:user,visibility:r.visibility,createdAt:'2026-01-01',versions:[]};if(!d)rows.push(target);target.versions.push({id:r.up,version:target.versions.length+1,filename:r.filename,size:r.size,notes:r.notes,objectPath:r.path,at:'2026-01-01'});r.done=true;return {data:{document_id:r.id,revision:++revision}}}
      if(name==='orbit_document_visibility_v1'){d.visibility=a.p_visibility;return {data:++revision}}
      if(name==='orbit_document_passport_v1'){Object.assign(d,a.p_fields);return {data:++revision}}
      if(name==='orbit_document_workpack_v1'){d.workpackLinks??=[];if(a.p_action==='link')d.workpackLinks.push({id:'link',activityId:a.p_activity,purpose:a.p_purpose,linkedByUid:user});else d.workpackLinks=d.workpackLinks.filter(x=>x.activityId!==a.p_activity);return {data:++revision}}throw Error(name)};
    const client={auth:{getUser:async()=>({data:{user:{id:user}}})},storage:{from:bucket=>{if(bucket!=='orbit-subsidiary-library')throw Error('legacy bucket');return {upload:async(path,file,opts)=>{if(opts.upsert!==false||files[path])throw Error('overwrite');files[path]=file;return {data:{path}}},download:async(path)=>({data:files[path]})}}}};
    window.fixture={calls,rows,fail:()=>failFinalize=true,readonly:()=>write=false,revoke:()=>active=false,open:id=>OrbitLibrary.open(id)};
    OrbitLibrary.init({scope,user,authorized:()=>active,writable:()=>write,client:()=>client,rpc:async(name,a)=>cmd(name,a),activities:()=>[{id:'activity-a',title:'Sample activity'}],customers:()=>[],memberName:()=> 'Owner A',refresh:async()=>{}});
  });
  await p.evaluate(()=>fixture.open(''));await p.getByText('No matching documents.').waitFor();
  await p.locator('[data-lib=upload]').click();await p.locator('input[type=file]').setInputFiles({name:'test.txt',mimeType:'text/plain',buffer:Buffer.from('sample')});
  await p.locator('[name=title]').fill('F18 test document');await p.locator('[name=description]').fill('description');await p.locator('button[type=submit]').click();await p.getByText('Saved successfully.').waitFor();
  await p.locator('[data-lib=edit]').click();await p.locator('[name=title]').fill('F18 updated');await p.locator('button[type=submit]').click();await p.getByText('Saved successfully.').waitFor();await p.getByRole('heading',{name:'F18 updated',exact:true}).waitFor();
  await p.locator('[data-lib=version]').click();await p.locator('input[type=file]').setInputFiles({name:'second.txt',mimeType:'text/plain',buffer:Buffer.from('second')});await p.evaluate(()=>fixture.fail());await p.locator('button[type=submit]').click();await p.getByText(/retry finalization/).waitFor();await p.locator('button[type=submit]').click();await p.getByText('Saved successfully.').waitFor();
  await p.locator('[data-lib=passport]').click();await p.getByText('Version history').waitFor();assert.equal(await p.locator('.lib-line').count(),2);await p.locator('[data-lib=cancel]').click();
  const downloading=p.waitForEvent('download');await p.locator('[data-lib=download]').click();assert.equal((await downloading).suggestedFilename(),'second.txt');
  await p.locator('[data-lib=close]').click();await p.evaluate(()=>fixture.open('activity-a'));await p.locator('[data-lib=linkpick]').click();await p.locator('[name=doc]').selectOption({index:1});await p.locator('button[type=submit]').click();await p.getByText('Workpack role: Reference').waitFor();
  p.once('dialog',d=>d.accept());await p.locator('[data-lib=unlink]').click();await p.getByText('Link removed.').waitFor();
  await p.locator('[data-lib=close]').click();await p.evaluate(()=>{fixture.readonly();return fixture.open('')});assert(await p.locator('[data-lib=upload]').isDisabled());assert(await p.locator('[data-lib=edit]').isDisabled());assert.equal(await p.locator('#orbitLibraryRoot').evaluate(e=>e.scrollWidth<=innerWidth+1),true);
  assert.deepEqual(errors,[]);const log=await p.evaluate(()=>fixture.calls);assert.equal(log.filter(x=>x[0]==='orbit_document_prepare_v2').length,2);assert.equal(log.filter(x=>x[0]==='orbit_subsidiary_document_v1'&&x[1].p_action==='finalize').length,3);console.log(label+': PASS upload, edit, retry, versions, download, link, unlink, read-only, no horizontal overflow');await p.close();
 }
 await b.close();
})().catch(e=>{console.error(e);process.exit(1)})
