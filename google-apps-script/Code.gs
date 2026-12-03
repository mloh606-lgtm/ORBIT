/**
 * ORBIT Calendar Bridge - Google Apps Script.
 * Owner: song.recruit@gmail.com.
 * Enable Calendar API in Apps Script > Services (advanced Google service).
 * Apps Script deploy > New deployment > Web app: execute as Me, access Anyone.
 * Secure the public endpoint using Script Properties ORBIT_SYNC_SECRET (high entropy).
 * Never paste a password or token into GitHub.
 */
const CALENDARS = ['song.recruit@gmail.com','classroom104186361625852751460@group.calendar.google.com'];
const ZONE = 'Asia/Kuala_Lumpur';
function doPost(e) {
  const reply = (data) => ContentService.createTextOutput(JSON.stringify(data)).setMimeType(ContentService.MimeType.JSON);
  try {
    const input=JSON.parse(e.postData.contents||'{}');
    const expected=PropertiesService.getScriptProperties().getProperty('ORBIT_SYNC_SECRET');
    if (!expected || !input.secret || input.secret !== expected) return reply({ok:false,error:'Forbidden'});
    const calendarId=String(input.calendarId||CALENDARS[0]);
    if(!CALENDARS.includes(calendarId))return reply({ok:false,error:'Unknown calendar'});
    const from=new Date(input.from),to=new Date(input.to);
    if(!Number.isFinite(+from)||!Number.isFinite(+to)||to<=from||to-from>400*86400000) return reply({ok:false,error:'Invalid date window'});
    let token,events=[],pages=0;
    do {
      const opts={timeMin:from.toISOString(),timeMax:to.toISOString(),singleEvents:true,showDeleted:false,maxResults:2500,timeZone:ZONE};
      if(token)opts.pageToken=token;
      const page=Calendar.Events.list(calendarId,opts);
      for(const ev of page.items||[]) {
        if(ev.status==='cancelled')continue;
        if(!ev.id||!ev.start||!ev.end)continue;
        const privacy=ev.visibility==='private'||ev.visibility==='confidential';
        events.push({
          id:ev.id,
          title:privacy?'Busy':(ev.summary||'Busy'),
          start:ev.start.dateTime||ev.start.date,
          end:ev.end.dateTime||ev.end.date,
          allDay:!!ev.start.date,
          location:privacy?'':(ev.location||''),
          description:'', // Avoid importing personal descriptions or guest details
          url:privacy?'':(ev.htmlLink||'')
        });
      }
      token=page.nextPageToken;pages++;
      if(pages>30)throw new Error('Too many pages');
    }while(token);
    return reply({ok:true,calendarId,events,from:from.toISOString(),to:to.toISOString()});
  }catch(err){return reply({ok:false,error:String(err.message||err)})}
}
