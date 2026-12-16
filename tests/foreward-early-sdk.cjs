const vm=require('node:vm'),fs=require('node:fs'),assert=require('node:assert/strict'),path=require('node:path');
const html=fs.readFileSync(path.join(__dirname,fs.existsSync(path.join(__dirname,'foreward.html'))?'foreward.html':'../foreward.html'),'utf8');
const start=html.indexOf("(()=>{'use strict';\n const timing="),end=html.indexOf('</script>',start);
const source=html.slice(start,end);
(async()=>{let count=0;const client={auth:{}};let w={supabase:{createClient(url,key,options){count++;assert.ok(url.startsWith('https://'));assert.equal(options.auth.persistSession,true);assert.equal(options.auth.autoRefreshToken,true);return client}}};
let ctx=vm.createContext({window:w,performance});vm.runInContext(source,ctx);assert.equal(count,0);w.forewardSDKLoaded();assert.equal(await w.FOREWARD_SDK_READY,client);assert.equal(count,1);assert.ok(Number.isFinite(w.FOREWARD_STARTUP_TIMING.sdkReady));
w={};ctx=vm.createContext({window:w,performance});vm.runInContext(source,ctx);w.forewardSDKFailed();assert.equal(await w.FOREWARD_SDK_READY,null);
console.log('PASS: early pinned SDK creates one client; absent SDK resolves recovery path')})().catch(e=>{console.error(e);process.exit(1)});
