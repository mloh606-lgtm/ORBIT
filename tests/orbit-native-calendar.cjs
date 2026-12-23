const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync('index.html','utf8'),chooser=fs.readFileSync('workspaces.html','utf8');
for(const token of ['function renderCalendar','orbitWeekInit','orbit_shared_ui_write_v2','orbit_shared_ui_context_v2','if(!scoped())window.ORBIT_GOOGLE'])assert(html.includes(token),token);
assert(!chooser.includes('calendarForm')&&!chooser.includes('orbit_subsidiary_calendar_create_v1'));
const ctx={window:{}};vm.runInNewContext(fs.readFileSync('orbit-utils-r71.js','utf8'),ctx);const shift=ctx.window.ORBIT_UTILS.shiftDays;
assert.equal(shift('2026-12-28',6),'2027-01-03');assert.equal(shift('2028-02-28',1),'2028-02-29');
console.log('PASS shared native calendar routing, date boundaries and tenant Google isolation');
