'use strict';
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict'),{spawnSync}=require('node:child_process');
const root=path.resolve(__dirname,'..'),dest=process.argv[2]?path.resolve(process.argv[2]):path.join(root,'dist');
assert(!fs.existsSync(dest),'Destination exists; choose an empty new path. Existing files are never deleted.');
const check=spawnSync(process.execPath,[path.join(__dirname,'verify-release.cjs')],{stdio:'inherit',cwd:root});assert.equal(check.status,0,'Release gate failed; nothing packaged');
const files=JSON.parse(fs.readFileSync(path.join(__dirname,'release-files.json'),'utf8'));
fs.mkdirSync(dest,{recursive:true});
for(const p of files){assert(/^[a-zA-Z0-9_.-]+$/.test(p));fs.copyFileSync(path.join(root,p),path.join(dest,p),fs.constants.COPYFILE_EXCL)}
assert.deepEqual(fs.readdirSync(dest).sort(),files.slice().sort());
console.log('Created '+dest+' with '+files.length+' approved runtime files. No deployment performed.');
