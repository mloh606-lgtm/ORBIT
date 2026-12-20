'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const html=fs.readFileSync(require('node:path').join(__dirname,'../foreward.html'),'utf8');
const mode=vm.runInNewContext(html.slice(html.indexOf('function nudgeMode('),html.indexOf('function refreshNudgeWarning('))+';nudgeMode');
for(const [args,expected] of [
 [['Nudge','preset','',false,'ceo'],'standard'],
 [['Nudge','custom','hello',false,'coo'],'custom'],
 [['Nudge','preset','specific',false,'coo'],'custom'],
 [['Nudge','preset','',true,'ceo'],'ceo_override'],
 [['Nudge','preset','',true,'coo'],'standard'],
 [['Request update','custom','hello',true,'ceo'],'standard']
])assert.equal(mode(...args),expected);
const fields={interventionNudgeWarning:{},interventionChoice:{value:'preset'},interventionNote:{value:''},interventionOverride:{checked:false}};
const ctx=vm.createContext({$:id=>fields[id],activeIntervention:{a:{ownerId:'m1',nudges:[{to:'m1',seen:false,at:new Date().toISOString()}]},action:'Nudge'},access:{executive_role:'ceo'},nudgeMode:mode});
vm.runInContext(html.slice(html.indexOf('function refreshNudgeWarning('),html.indexOf('function openIntervention('))+';refreshNudgeWarning()',ctx);
assert.match(fields.interventionNudgeWarning.textContent,/awaiting a response.*Standard sends/);
fields.interventionNote.value='Specific instruction';vm.runInContext('refreshNudgeWarning()',ctx);assert.match(fields.interventionNudgeWarning.textContent,/still send this custom message/);
fields.interventionOverride.checked=true;vm.runInContext('refreshNudgeWarning()',ctx);assert.match(fields.interventionNudgeWarning.textContent,/still send this CEO override/);
ctx.activeIntervention.a.nudges=[];vm.runInContext('refreshNudgeWarning()',ctx);assert.equal(fields.interventionNudgeWarning.hidden,true);
console.log('PASS: 6 mode routing + 4 pending warning tests.');
