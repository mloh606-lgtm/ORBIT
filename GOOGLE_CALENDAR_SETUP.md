# Google Calendar → ORBIT calendar (Apps Script bridge)
Branch: feature/google-calendar-project-import-2026-12-03. Production is not changed by this branch.
Google source account: song.recruit@gmail.com.
No Google account password and no paid Google Cloud subscription are required.

## 1. Supabase
Apply the included additive Google events migrations (base and atomic-sync revisions) to project `eqjhqcculoejgsfkosyo`.
Deploy `supabase/functions/orbit-google-sync/index.ts` as edge function `orbit-google-sync` with JWT validation.
Set secrets in **Supabase Dashboard → Edge Functions → Secrets**:
- `ORBIT_GAS_URL`: Web app deployment URL ending /exec
- `ORBIT_GAS_SECRET`: long random secret, identical to the Apps Script Script Property `ORBIT_SYNC_SECRET`.
- Supabase built-in service-role and URL keys are used only inside the Edge Function; never copy these to GitHub or browser.

## 2. Google Apps Script (owner action)
1. Sign into https://script.google.com using song.recruit@gmail.com.
2. Create an Apps Script project, paste `google-apps-script/Code.gs`.
3. Left **Services → + → Google Calendar API → Add** (advanced service). Select correct calendar account.
4. Project Settings → Script properties → add `ORBIT_SYNC_SECRET` with a new long random secret.
5. Deploy → New deployment → Web app → Execute as **Me** → Who has access: **Anyone** (endpoint verifies shared secret).
6. Authorise calendar **read-only** scope. Apps Script will request permissions; review the consent screen. To enforce least privilege, add `oauthScopes: ["https://www.googleapis.com/auth/calendar.readonly","https://www.googleapis.com/auth/script.external_request"]` to Apps Script manifest, adjusting per API needs.
7. Copy deployed /exec URL into Supabase `ORBIT_GAS_URL`; store the matching secret in Supabase (never in repository).
Do not visit /exec and expect calendar data: only authenticated POST calls with secret succeed.

## 3. ORBIT
Deploy the updated `index.html` on Cloudflare **only after** completing the bridge setup.
The Calendar menu imports events into `orbit_google_events`; imported entries appear alongside existing ORBIT activities.
Click any Google event and assign it to one existing project, select a responsible team member and add internal notes.
Internal fields are protected from Google resynchronisation.
Manual Sync Now is restricted to authenticated administrators.
Google Calendar remains the source for event time/title, including rescheduling and cancellation.

## 4. Acceptance tests
- Test one meeting appears in ORBIT; repeat Sync Now and confirm no duplication.
- Move the meeting in Google; Sync Now and confirm it moves with project assignment preserved.
- Cancel it in Google; Sync Now and confirm it disappears.
- Edit ORBIT internal project and note; Sync Now and confirm they persist.
- Confirm existing ORBIT activities, projects and deadlines are unchanged.
- Test event privacy, team/administrator role limits and Asia/Kuala_Lumpur timestamps.
- Confirm a failed Google sync never deletes imported calendar events.
Note: initial import covers approx. previous 3 and next 12 months; older events are not imported.
