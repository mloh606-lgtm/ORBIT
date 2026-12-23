# Hybrid operational records — reviewed migration candidate
Status: NOT APPLIED. Production migration action was declined. Keep main and live schema unchanged pending renewed approval. No Cloudflare deployment.

## Audit
NexPipo revision 323 held 66 activities, 21 customers, 5 members, empty notes/sprints; both JEV and PipoNex Ops had draft snapshots (0 activities, 5 default roster slots). The source legacy workspace has nine existing write triggers (edit guard, timeline capture, cookie sync, Nudge guard, persona guard, project guard, recovery snapshot, integrity guard, cookie marker guard). Separate relational tables still use legacy authority rather than tenant membership: projects/milestones/risks/scenarios/insights/metrics, intray, meeting decisions, calendar, documents/versions/workpacks, directions/harvest/cookies, private history/recovery, timeline, locks and organisation configuration. Do not allow new subsidiaries onto those paths.

## Candidate
One private `operational_records` relation for all subsidiaries and collections, with scoped ordinal identity and indexed subsidiary+collection+record ID. A per-workspace record-set holds scalar metadata, array keys (including empty arrays), and source revision. Backfill preserves all JSON values and array order; original source is not changed. Compatibility triggers synchronize tagged records transactionally on the existing guarded source writes. Snapshot API reconstructs from tagged rows, using the existing active membership/legacy read boundary. FOREWARD group totals count scoped activity rows directly. Revision checks fail closed for missing/stale source rows. No direct client table grants or sync execution. No new write RPC and no activation.

The separate workspace snapshots remain compatibility write sources during the transition, not new independent databases. This is an incremental migration, not a finished canonical row-level write architecture. Existing app writes and legacy detail FOREWARD still work against NexPipo only; current UI does not switch subsidiaries.

## Validation
Read-only SQL rehearsal on real source data reconstructed all three payloads exactly (NexPipo 92 array records; each draft 5). Existing nine JS regression suites passed: action layout, activity timeline, update layout, choreography attribution/persistence, completion sync, session resilience, subsidiary registry, group overview. SQL migration and rollback-only integration/security suite are prepared but NOT executed; production application was declined. The private RLS tables, app integration and live security verification remain approval gates.

## Release gates
1. Review pending migration; apply first to staging if available, then run rollback-only SQL tests and security advisors before any live cutover. Confirm exact parity and bounded lock/write performance. Record the actual migration version under supabase/migrations after approval.
2. Port activity-level write permissions, edit locks, revision/CAS and activity history to subsidiary-scoped records. Keep one writer of truth; only retire compatibility mirror after all legacy clients migrated.
3. Add subsidiary FK, tenant-aware RLS and composite references for each relational module, preserving existing NexPipo IDs and history. Tenant-tagged files/paths and external calendar sync require separate isolation tests. Do not simply allow all users to select a subsidiary tag.
4. Route all UI commands, cache, background loads and writes by authorised workspace and implement selector. CEO/COO role follows each membership; Super Admin governance alone does not grant operational visibility.
5. Verify all three workspaces with isolated records, revoked access, concurrent edits, cross-company same IDs, group totals and detailed intervention target. Keep drafts inactive until all modules and security tests pass.
