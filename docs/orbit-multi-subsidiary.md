# PipoNex Group — ORBIT subsidiary programme

## Mandatory design requirements
- One ORBIT application with multiple independent operational workspaces and one sign-in identity per person.
- One FOREWARD at PipoNex Group level: consolidated oversight and subsidiary filters only for the executive memberships the current user is authorised to access. No separate subsidiary FOREWARD instances.
- Initial operational workspaces: NexPipo (existing live workspace), PipoNex Ops (parent company's operating team, draft), JEV (sister division, draft). Group oversight is not a fourth operational workspace.
- Exactly two designated Super Admins, with equal cross-subsidiary administration privileges. Existing administrators do not become Super Admins automatically.
- A person's membership record holds subsidiary-specific persona, CEO/COO designation and access status. The same identity can have different roles across subsidiaries.
- CEO/COO logic is shared across all subsidiaries; access must be enforced server-side, not by filtering a shared response in the browser.
- Concise instructions must remain beside every setup form. Preserve current interface, navigation, performance and existing data.

## Phase 1: registry and draft setup
Settings & Governance → Subsidiaries:
1. Meng Loh and Stephanie Ong are the two confirmed Super Admins. No self-elevation.
2. NexPipo is registered using the existing legacy workspace identity; PipoNex Ops and JEV are registered as drafts. Use Create draft to add further subsidiaries.
3. Select the draft, enter a person's sign-in email, select persona and CEO/COO if appropriate, then save. Repeat per subsidiary. Edit the row to revoke draft access.
4. Drafts cannot be opened or invite users. Do not put new sister-division users into the legacy allowlist. That still grants the existing workspace's access.

The registry deliberately cannot activate subsidiaries and is not used for runtime business-data authorization. It is isolated from current data; existing roles continue to work. The legacy membership seed is a snapshot, not a second live identity source. At cutover reconcile the snapshot with current legacy users.

## Required cutover, before onboarding real sister-division users
1. Inventory all exposed tables, views, definer functions, triggers, storage policies, jobs and Edge Functions. Identify hard-coded singleton workspace/organisation accesses, global slots and global executive-role checks. Include legacy and less frequently visited pages.
2. Tenant-scope workspace and organisation profiles, business objects (projects, customers, decisions, risks, milestones, metrics, scenarios, intray, meetings), calendar/Google sync, timeline/acknowledgements, activity leases, cookie ledgers, direction commitments/outcomes/credits, documents/storage/workpacks, personas, recording/recovery and audit history. Use composite keys or validated tenant foreign keys for related objects; preserve existing ID semantics within the original workspace.
3. Server-authorize every request from authenticated identity plus explicit subsidiary identifier. Security-definer RPCs must independently enforce membership and role rather than trusting client filters. No global legacy fallback for a new subsidiary. Existing clients must be blocked from reading sister-company records. Revoke directly callable legacy paths before activation.
4. Treat membership and executive designation as the single runtime authority. Configure two Super Admins through an audited operator procedure; ensure both active, and prevent leaving fewer than two at cutover. Confirm required group CEO/COO access explicitly.
5. Connect ORBIT, FOREWARD and admin to the same validated workspace context. Keep tab/session/cache and draft keys subsidiary-specific; release edit locks and flush or preserve unsaved changes before switching. Use a compact header selector; no new navigation layer. Scope all background requests, realtime subscriptions and request callbacks; discard stale responses. Show a concise instruction next to the switcher.
6. Backfill all existing records to the original subsidiary with a checkpoint and row-count/summary reconciliation. Initialise new subsidiary empty. No production copy to a sister division.
7. Verify with two subsidiaries and multiple roles: request forgery, direct table/RPC access, ID substitution, revoked membership, mixed-role CEO/COO, observer, same user across two tenants, stale tab/refresh, subscriptions, files, timeline, calendar and sync, lock isolation, history recovery, caching, mobile and performance. Run existing regression suites. Security and performance advisories must be reviewed.
8. Only then enable active workspace selection, invitations and new subsidiary access. Deployment requires Meng's approval; do not consume Cloudflare credits automatically.

## Confirmed decisions and remaining gates
- Two Super Admins: Meng Loh and Stephanie Ong (confirmed and appointed).
- Three operating workspaces: NexPipo, PipoNex Ops, JEV (registered). Only NexPipo is live.
- Single PipoNex Group FOREWARD; until cutover its live totals are explicitly labelled NexPipo only.
- No new executive or subsidiary membership granted without explicit instruction. Global administrative governance does not imply group-wide operational authority.
- Full tenant isolation and authorised group consolidation remain release gates.

## Phase 2A — read isolation and group overview (implemented)
- New draft subsidiaries receive their own empty, private workspace snapshot at revision 0. No copy of NexPipo data and no direct client table grants. NexPipo remains the live legacy workspace.
- `orbit_workspace_directory_v1()` returns only the caller's authorised live workspace IDs, names, personas and executive designations. Legacy permissions are read from the existing allowlist. New tenants require an active registry status, activation timestamp, explicit active membership and a matching bound Supabase Auth UUID and email.
- `orbit_workspace_snapshot_v1(p_subsidiary)` reads only a specified authorised workspace; no implicit selection or fallback. `foreward_group_overview_v1()` returns per-company and total activity counts only for authorised CEO/COO administrators. The closed-status definition matches FOREWARD. The group overview performs its request when opened, not during startup.
- PipoNex Ops and JEV remain inactive and empty. No identity bindings or operational memberships have been granted to them. Only the operator can enable the activation gates; do not activate until remaining modules are complete.
- The snapshot API is read-only. Do not attach regular ORBIT writes to it yet: legacy writes, activity locks, documents, calendar, meetings, cookies, directions, history and recovery still use the existing single-tenant authorities. The existing FOREWARD detailed actions apply to NexPipo; the new group overview is aggregate-only.
- Rollback-only SQL tests verify draft gating, same IDs in different workspace payloads, mixed memberships, group aggregation, rejected foreign/unknown workspace IDs, revocation, identity binding, no legacy fallback, authenticated role permissions and no direct/anonymous access. A frontend test checks on-demand loading and stale-session discard.

## Next engineering gates
- Port and test all existing write guards, per-subsidiary member slots and identity onboarding, edit leases, timeline, calendar, agendas, nudges, files and operational tables, plus scope-aware audit/recovery. The legacy read and write paths may only serve NexPipo. Do not add sister-company users to the legacy allowlist.
- Route each app request through explicit workspace context, including cache, background tasks, mutations, and file access. Only then expose live switching or activate the new tenants. Group detailed interventions must carry the recipient subsidiary ID.


## Phase 2B — scoped activity-write pilot and workspace selection
- `orbit_subsidiary_activity_write_v1` accepts an explicit subsidiary ID, expected revision, command and title. New IDs, creator, owner and timestamps are generated server-side. Only create and rename are supported; no arbitrary JSON, reassignment, completion, deletion or choreography modifications. Existing activity ordering and all unrelated fields remain intact.
- Each active new-tenant membership requires an operator-bound, unique local member slot (1–5). Slot bindings must not be recycled or changed after operational records exist. No slots are assigned by this migration. The same identity may have separate slots and personas in different subsidiaries. Observers and unbound members cannot write; members rename their own created activities, leads/PMs/admins can rename within their authorised subsidiary. Explicit membership is required even for Super Admins and executives.
- Every write checks matching Auth UUID/email, active subsidiary, activation marker, active membership and revision. Authorization rows and snapshot are locked for the transaction, changes propagate to the tagged operational rows and audit. Legacy writes remain entirely on their original path. The current create/rename pilot uses revision conflicts (not a long-lived editing lease).
- Open **Workspaces** in ORBIT's header; it opens a separate tab to avoid discarding unsaved NexPipo work. Select an authorised workspace. NexPipo opens the existing app. Active new tenants open only the limited activity pilot: create, rename and read, as authorised. Drafts never appear. The page has its own sign-in entry, does not cache business records locally, rejects invalid deep links and clears data on scope or session changes. FOREWARD remains group-only.
- No new workspace was activated and no memberships or live data were modified. Do not use the pilot to onboard sister-company users yet. Port and verify all other operations, scoped locks, full lifecycle, identity/slot administration, recovery, calendar, Nudge, documents and executive actions before activation.

### Juliana — UX acceptance checkpoint (required before deployment)
- Match ORBIT's compact purple styling; stable header, visible workspace name, consistent labels, aligned input/action heights, 44px touch controls and predictable keyboard focus.
- Check desktop at 1280px and mobile at 375px: no overlaps/clipping, one clear workspace selector, no horizontal scrolling, readable activity names and error messages, action controls only where permitted.
- Switch between authorised workspaces, cancel a switch with an unsaved title, test revision conflict feedback, observer read-only mode and sign-out. Verify the old NexPipo tab remains intact. Confirm the group view is not an operational workspace.
- Source checks and simulated security tests are engineering checks, not Juliana's personal sign-off. Run `node scripts/test-workspaces-browser.cjs` with Playwright/Chromium and obtain her visual/usability acceptance before activation or deployment. Browser runtime was unavailable in the implementation environment, so real-screen confirmation remains open.

## Phase 2C–2D increment — activity lifecycle and Super Admin Kit (23 Dec 2026)
- Scoped create/edit, assign, progress, complete, cancel, reopen, updates and update acknowledgements. Only the assigned owner may complete; completion/reopen history is retained. No automatic reordering or arbitrary payload writes. Explicit per-person choreography reordering is still pending.
- The database holds a 90-second lock per subsidiary/activity/tab, renewed every 30 seconds by the activity dialog. A conflicting editor is identified; stale revisions and wrong tokens are denied. The previous rename API cannot bypass an existing lease. Close releases the lock, abandoned tabs expire. Updates and acknowledgements are stored on the scoped activity, not delivered to legacy My Day.
- Settings & Governance → Subsidiaries includes a draft setup wizard for existing and new subsidiaries. Choose a company, save or resume eight setup steps. People and executive appointments use the existing membership forms. Bind a verified sign-in identity to an immutable draft slot; this never enables live access. NexPipo is protected and remains managed using its original settings. Setup notes are planning metadata, not applied operating configuration.
- The wizard lists readiness blockers and cannot activate any subsidiary. The original two Super Admin appointments remain unchanged. No new invitations, memberships, or production slot bindings were granted by the migration.
- Phase 2E/F remain release blockers: calendar/Google sync, Nudges, weekly agenda, projects, documents/storage, group executive actions, explicit choreography reordering, end-to-end notification and full runtime integration. The limited activity pilot is not a full ORBIT replacement.
- Juliana checkpoint: verify wizard progress/resume, labels, consistent action placement, member binding, activity form alignment, lock-warning visibility, focus and mobile layout. Visual/browser acceptance is not yet signed off. No activation or deployment before approval.


## Phase 2E/F incremental commands — personal choreography and executive Nudge
- The personal queue uses explicit full-queue ordering for the logged-in member only. The server validates the exact eligible open-activity set and expected revision, stores ranks by member/day and preserves record ordinals and other members' ranks. The pilot provides up/down controls with explicit Save order, carrying the latest saved ranks forward across days. Scheduling/returning others' work and full choreography attribution parity remain pending.
- Scoped CEO/COO Nudge send supports standard (24-hour/pending guard), custom and CEO-only override. Recipient is the existing active accountable owner in that subsidiary. Recipient-only acknowledgement is recorded. The limited pilot exposes send/ack commands; existing production FOREWARD remains NexPipo detailed operations plus authorised group totals, not cross-subsidiary interventions.
- Calendar/Google sync, meeting agendas, projects, documents/storage, group executive interventions and full UI parity remain gates. No activation.
- Date validation was corrected in a follow-up migration after the rollback test exposed an over-escaped date regex.

### Native calendar increment (23 Dec 2026)

- The workspace Calendar tab presents a Monday–Sunday week in Malaysia time, with Today and previous/next controls. The date, optional local time, activity type and location belong to the existing tagged activity record; no parallel calendar records or external event IDs.
- Create in an active authorised workspace, using the current revision. Open an entry to edit, assign, complete or reopen through the existing activity dialogue and lease. An observer may view entries but cannot write. No Google integration is enabled for sister subsidiaries; the legacy NexPipo calendar and sync files are unchanged.
- Juliana review checkpoint before activation: inspect desktop seven-column and mobile stacked days (including long titles/location, empty days and status), keyboard focus, 44px controls, labels, date navigation, edits and concurrency messages. Browser-based visual validation and human sign-off are outstanding. No subsidiary activation or Cloudflare release is authorised by this increment.

### Scoped operational registers and FOREWARD navigation (23 Dec 2026)
- Agenda topics, meeting dates, discussion, decisions, verified assignee and next step use the same tagged record relation as activities. Agenda editing is admin-only (including authorised subsidiary CEO/COO). No minutes notifications or automatic duplicate activities.
- Projects support title, scope, lead, start/deadline, status and archive; admin/lead/PM can maintain them. An authorised activity editor may link the activity to a current project in the same workspace. Existing plan order and foreign workspace records are unchanged.
- Documents currently supports scoped HTTPS reference metadata with creator/elevated editing, archival, and safe external link presentation. This is not a file storage or versioning implementation; actual file access remains controlled by the document provider. Do not place confidential public-share links in the register. Private subsidiary file uploads, storage policies, workpack/version links and full document parity remain a release gate.
- Register updates use the existing private leases with collection-qualified record keys, 90-second expiry, revision checks and actor audit. No generic payload replacement or direct table grants. The FOREWARD group overview links authorised executives to the particular operational workspace; detailed group-native interventions remain pending.
- Juliana checkpoint: review compact register tabs, desktop/mobile long titles, named lock message, decision/next-step labels and selector, project milestone links, document link treatment, keyboard/touch targets and archive confirmation. Actual screen testing and sign-off pending; no activation or Cloudflare deployment.

### Private files and direct group Nudge increment (23 Dec 2026)
- Documents now includes a shared private file bucket for sister subsidiary uploads (25 MB per version). Passports and immutable version histories are records in the existing tagged operational relation; file bytes use one common Storage bucket partitioned by the subsidiary/document/version UUID path. This is workspace-private, not individual-private; authorised workspace observers can read finalized versions but cannot upload.
- Upload reserves a server-selected, expiring path for the verified writer; finalization verifies the Storage object, owner and byte size before publishing the passport/version. No client upsert, public links, signing or direct metadata writes; restrictive bucket guards counter existing permissive policies without changing the NexPipo bucket. Download uses the current JWT, and checks live workspace membership. Failed or abandoned upload reservations expire after 15 minutes. Unfinalized blobs are inaccessible to users and require operator cleanup via Storage API; do not delete Storage metadata directly. Private-workpack linking, lifecycle cleanup and full legacy document parity remain pending.
- Group overview now provides a subsidiary-scoped open-activity review and Nudge send for authorised CEO/COO administrators (standard guard, custom, CEO override). No legacy fallback or document payload in executive detail. Group-only executive sign-in without a legacy FOREWARD account remains a gate; the existing detailed NexPipo view is unchanged.
- Tests cover reservation paths, missing-object rejection, observer and foreign denial, restrictive policies, scoped executive view/Nudge and legacy parity. Actual binary upload/download and version finalization must be tested with staging identities; no real sister workspace was activated. No signed URLs or live test files were created.
- Juliana checkpoint: inspect file/version register, upload progress and retry/expiry feedback, document links, download placement, FOREWARD activity review and Nudge modes on desktop and mobile. Chromium launcher was present but executable missing; visual validation/human sign-off remain pending.

### FOREWARD access derived from subsidiary executive designations
- No additional FOREWARD account or permission is needed. The bootstrap uses the existing authorised subsidiary CEO/COO designations (including the current legacy NexPipo registry representation). It returns the group overview in the same request. Non-executives, inactive membership and draft companies are excluded.
- Sister-company-only executives receive the group overview and scoped activity/Nudge controls, with no legacy workspace, tray, organisation, commitments or outcomes. Mixed-role executives receive only their authorised companies; CEO override is checked in the selected subsidiary, not against a global CEO flag. NexPipo executives retain the complete existing legacy view. Role changes take effect on the next authenticated request.
- The workspace selector offers a FOREWARD link only when the caller has an eligible executive workspace. The group-only view hides legacy links, search and detailed screens; it uses the same sign-in/session. No changes to appointments, activation or Google sync.
- Rollback test exercises distinct CEO/COO designations, ordinary members, drafts, role revocation, sister-only response minimisation, and existing NexPipo executive bootstrap parity. Juliana visual sign-off is still pending.
