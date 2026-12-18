'use strict';
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto'),vm=require('node:vm'),assert=require('node:assert/strict'),{spawnSync}=require('node:child_process');
const root=path.resolve(__dirname,'..'),read=p=>fs.readFileSync(path.join(root,p)),manifest=JSON.parse(read('release-manifest.json')),files=JSON.parse(read('scripts/release-files.json'));
const hashed=files.filter(p=>p!=='release-manifest.json').sort();
assert.equal(new Set(files).size,files.length,'duplicate release paths');
assert.deepEqual(Object.keys(manifest.git_blob_sha1).sort(),hashed,'manifest/allowlist mismatch');
assert.match(manifest.source_commit,/^[a-f0-9]{40}$/);
let syntaxCount=0;
for(const p of files){
 assert(/^[a-zA-Z0-9_.-]+$/.test(p),'unsafe asset path: '+p);
 const bytes=read(p);
 if(p!=='release-manifest.json'){const sha=crypto.createHash('sha1').update('blob '+bytes.length+'\0').update(bytes).digest('hex');assert.equal(sha,manifest.git_blob_sha1[p],'release fingerprint mismatch: '+p)}
 if(p.endsWith('.js')){new vm.Script(bytes.toString(),{filename:p});syntaxCount++}
 if(p.endsWith('.html')){
  const html=bytes.toString();
  for(const m of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)){
   if(/\bsrc\s*=|application\/json|application\/ld\+json/i.test(m[1])||!m[2].trim())continue;
   new vm.Script(m[2],{filename:p});syntaxCount++;
  }
  for(const m of html.matchAll(/(?:href|src)=["']\.\/([a-zA-Z0-9_-]+\.(?:html|js|css|json|webp|svg|webmanifest))(?:[?#][^"']*)?["']/gi)){
   assert(files.includes(m[1]),'runtime dependency absent from allowlist: '+p+' -> '+m[1]);
  }
 }
}
const tests=fs.readdirSync(path.join(root,'tests')).filter(p=>p.endsWith('.cjs')).sort();
assert(tests.length>0,'no regression suites found');
for(const p of tests){const result=spawnSync(process.execPath,[path.join(root,'tests',p)],{stdio:'inherit',cwd:root});assert.equal(result.status,0,'FAILED: '+p)}
console.log('PASS '+tests.length+' regression suites, '+hashed.length+' runtime hashes, '+syntaxCount+' JavaScript syntax checks and runtime dependency allowlist.');
