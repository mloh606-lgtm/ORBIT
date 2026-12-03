# ORBIT Google Calendar integration — Song Recruit + JEV Talent Development

The ORBIT calendar imports read-only meeting information from two calendars:
- Song Recruit: `song.recruit@gmail.com` (green)
- JEV Talent Development: `classroom104186361625852751460@group.calendar.google.com` (orange)

Only authorised ORBIT administrators may click **Sync Now**. Each calendar is imported in three bounded stages (6 calls total). The rolling import window is the previous 3 months plus the next 12 months. Google owns the meeting titles/times; ORBIT stores project assignment, responsible person and internal notes separately, and resyncing preserves those internal fields. No Google password is needed.

## Already installed
- Supabase database `public.orbit_google_events` and `orbit_apply_google_events` accept both calendar IDs.
- Supabase Edge Function `orbit-google-sync` handles `stage=0..5`; it checks the authenticated ORBIT administrator, calls Google Apps Script with the secret, and upserts only Google-owned fields.
- ORBIT calendar integration `orbit-google-calendar.js` shows the two sources in green and orange and runs all six stages on Sync Now.
- Existing ORBIT workspace activities are not overwritten.

## REQUIRED: Update Song's existing Google Apps Script deployment

1. Song signs in at https://script.google.com/ with `song.recruit@gmail.com` and opens the **existing ORBIT Calendar Bridge** project.
2. Replace the entire `Code.gs` with the current `google-apps-script/Code.gs` file in this repository. The code has a `CALENDARS` allowlist of the two calendar IDs and reads `input.calendarId` provided by ORBIT.
3. Keep the existing `ORBIT_SYNC_SECRET` Script Property unchanged; **do not paste it into source code**.
4. Ensure **Services → Calendar** is enabled and read-only Calendar scope is authorised.
5. Choose **Deploy → Manage deployments → Edit** (pencil) on the existing Web App deployment; under Version choose **New version**, then **Deploy**. Execute as **Me** (Song), web app access **Anyone**; the secret protects the POST endpoint. Editing the existing deployment keeps the same `/exec` URL and existing Supabase secret.
6. If creating a different Web App deployment instead, update Supabase Edge Function secret `ORBIT_GAS_URL` to the new `/exec` URL. The Supabase `ORBIT_GAS_SECRET` must match the GAS `ORBIT_SYNC_SECRET` Script Property.
7. The Google Script manifest `google-apps-script/appsscript.json` specifies calendar read-only access.

## Acceptance test

1. Ensure the latest Cloudflare static assets are published from GitHub `main`, including the updated `index.html` and `orbit-google-calendar.js`. Refresh the browser.
2. Open ORBIT → Calendar as an administrator, click **Sync Now**; watch stages **1/6 to 6/6**. The JEV calendar runs stages 4–6.
3. On **4 December 2026**, JEV must show **test test test** (9 AM), **Prasarana Talent Platform Demo** (2:30 PM), and **Testing 123** (10 PM), unless Google changes these events.
4. Repeat Sync Now and ensure no duplicates, move the Google test event and resync to ensure the time updates, and ensure ORBIT project/owner/notes remain intact.
5. Confirm cancellations disappear, the two calendar sources are visually distinct, and existing ORBIT activities remain unchanged.

**Privacy:** Calendar readers in ORBIT can view imported nonprivate meeting titles. Private events are shown as Busy. Obtain approval from calendar owners before broadly exposing calendar events to ORBIT members.
