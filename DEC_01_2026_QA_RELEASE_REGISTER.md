# ORBIT + FOREWARD — 1 December 2026 development / QA register

## Release position
This is a **review branch**, not a production rollout. Existing live customer data, users, Supabase schema and deployment are unchanged.

## Implemented in branch
- [x] Activity-filter buttons (All / Upcoming / Open to-dos / Overdue / Done)
- [x] Task status badge opens details
- [x] Creator-only editing controls in ORBIT activity modal and stage/done/delete actions (UI safeguard only)
- [x] One accountable lead plus optional co-lead on new/edited activities
- [x] Customer status buttons
- [x] Customer card, sortable list, and activity intensity heat displays
- [x] Customer sorting by name, last encounter and most activities
- [x] Calendar overdue heat toggle
- [x] Calendar KPI count drilldown
- [x] Operational dashboard clickable KPI counts and task details
- [x] T-1, T-2, T-3, T-7 upcoming due-work counts
- [x] FOREWARD CEO instructions and request types (Action / Inquiry / Discussion), preserved as descriptive text
- [x] In-tray category routing, named team members, and creation of actual ORBIT tasks via optimistic revision RPC when lead assigned
- [x] JS parsing checks completed for index.html, mobile.html, foreward.html, orbit-intray.html

## Remaining (must complete before live release)
- [ ] **Critical: Enforce creator-only task writes on the server.** orbit_workspace is one shared JSON document: UI checks do NOT prevent direct API writes or changes caused by concurrent merges. Introduce task-level records/RLS or secure server RPC that checks old vs new activity objects against authenticated member identity. Preserve admin exception only if specified.
- [ ] **Critical: End-to-end UAT with two distinct signed-in member accounts**, roster changes, concurrent task edits, create / view-only / delete / overdue, and offline recovery.
- [ ] Distinguish *viewing another person's records* from *impersonating their identity*: top-right working identity must remain fixed to Supabase login; add separate view-as filter.
- [ ] Allow team-display-name changes by authorised members with secure role policy; currently cloud roster display names are administrator-managed.
- [ ] Full customer-project linking from In-tray (current customer/project routes create tasks but do not yet select and attach a specific customer/project).
- [ ] FOREWARD structured enquiry and discussion threads, decisions, replies, comments and persistent report notes (current purpose is tagged in In-tray description).
- [ ] Rescheduling action from report and exception dialogs with creator/server permission checks (current task detail points to full workspace).
- [ ] Relationship *proximity map* beyond activity-volume sort and intensity cards.
- [ ] Google Calendar OAuth consent, event mapping, token storage, per-member sync preferences, conflict and duplicate handling; current ICS export remains available.
- [ ] Numeric priority policy/decision-support logic across dashboard (priority/effort are visible but no standard scoring).
- [ ] Live-browser mobile QA (iOS Safari, Android Chrome), accessibility and keyboard testing.
- [ ] Regression tests for all five views, especially drag/drop and sync after task ownership changes.

## UAT scenarios
1. Log in as two different users. Both see all activities; only the actual creator can mutate a task. Attempt direct REST / RPC change to confirm backend denial (expected to fail until permission architecture completed).
2. Rename a member in the cloud roster and verify all filters/calendar/team cards display the same name; ensure slot numbers do not leak as identities.
3. Create task with lead m2 and co-lead m3; refresh both clients; confirm assigned owner, co-lead and creator remain distinct.
4. Click each activity status, KPI count, due-work countdown, and calendar heat toggle. Verify correct records.
5. Create customer; switch between card/list/heat, sort recent/volume, filter statuses.
6. From FOREWARD add CEO instruction, Inquiry and Discussion with and without due date; ensure all initially stay in the In-tray.
7. In-tray route to ORBIT task with assigned lead; confirm the item is created once and remains idempotent on re-attempt.
8. Force concurrent workspace revision and retry route; verify error message and no false organised status.
9. Confirm archived, completed or cancelled work does not appear as overdue.
10. Confirm no operation changes live production without explicit branch merge and deployment.

## Calendar sync design — confirmed 1 December 2026
One shared Google Calendar → ORBIT only. Administrator authorises read-only access once. Authorised team members initiate imports using Sync now. No automatic refresh, scheduled imports or background synchronisation. Use calendar ID and event ID for idempotent imports; preserve ORBIT-owned customer links and notes, handle cancellations and recurring events, and protect private event details. Secure tokens server-side. Show last successful sync and imported/updated/cancelled counts. OAuth and live sync are not yet implemented.
