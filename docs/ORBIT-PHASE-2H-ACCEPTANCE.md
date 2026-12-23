# Phase 2H — acceptance and release readiness
23 December 2026 · Baseline `b147f68be262f26477d295047bb421091565b92c`

## Scope and current decision

**Hold Cloudflare release and subsidiary activation.** No new memberships, appointments, activation markers, migrations, external calendar integrations or deployments were made during this review. JEV and PipoNex Ops are drafts with zero members; NexPipo is legacy/live with three memberships and 66 activities (workspace revision 323 at the final read).

## Source changes and engineering checks

- Super Admin Kit clears previous confidential setup details and planned member fields when a registry refresh cannot verify management authority. An in-flight setup save or bind response cannot reintroduce the cleared state. Account change or sign-out hides the admin interface and reloads under the current session.
- The appointment register explicitly states when the filter has no appointments; stale/unavailable results are not presented as an empty successful register. If the write succeeds but a refresh fails, the status distinguishes the two outcomes.
- The wizard wording explains that it resumes at the last saved step; unsaved-step/target discard confirmation continues to work. The form has scoped input/textarea width and mobile touch-height rules. These are source-level accessibility/layout changes; not a visual sign-off.
- Local release verifier: **28/28 regression suites, 32 runtime fingerprints, 25 inline/external JavaScript syntax checks**, runtime allowlist verified. The new VM test covers saved-step resume, cancelled step/target switch, permission-loss clearing, stale save response, failed refresh, empty filter and mobile control source contract.

## Database acceptance

Ten rollback SQL suites passed against the configured project:
- role-derived FOREWARD access; scoped activity writes; calendar; private documents & FOREWARD; executive choreography/Nudge; activity lifecycle; scoped registers; setup kit; subsidiary read isolation; unified executive kit.
- The old registry bootstrap test refused to run because appointments already exist; pass/fail on a newly configured staging database remains outstanding. The legacy timeline mutating test and hybrid test marked staging-only were not rerun.
- Supabase advisor findings: leaked-password protection disabled; 33 public authenticated security-definer function warnings; 27 RLS-enabled/no-policy information notices; one unindexed FK and 14 unused-index info notices. Warnings require review, not blanket grant revocation or indexing. These are not evidence of an exploit; the tested scoped operations passed. No database setting was changed.

## Juliana acceptance matrix — still open

| Test | Evidence required |
|---|---|
| Settings → Subsidiaries | Chromium desktop 1280px/mobile 375px screenshots; filter/empty states, long names and emails, no overlap or horizontal page scroll, aligned labels/controls, readable feedback |
| Setup | Draft create, save and resume, discard cancellation, member binding, revision conflict, loss of permission; no activation button |
| Operational workspace | Authorised switching, observer read-only, lock conflicts, lifecycle/timeline, choreography, native calendar weeks, agenda, projects, document version register |
| FOREWARD | CEO and COO only for respective authorised subsidiaries; mixed roles, revocation, no cross-tenant data, positioning of Nudge controls, legacy NexPipo retained |
| Staging files | Real binary upload/download, finalization, failed upload and permission-revocation handling with disposable staging identities |
| Release readiness | Confirm full operational parity expected for launch, remaining legacy/workpack and recovery gaps, privileged function audit and password protection; capture Juliana's actual acceptance |

Browser test attempted locally using the repository's Playwright fixture: `/usr/bin/chromium` launcher exists, but its executable is missing. The cloud browser does not permit opening the isolated local-file fixture. No live browser acceptance or human sign-off is claimed. The deployed Cloudflare application is not the current source; do not treat inspection of the old production UI as acceptance of this release.

## Activation sequence (future, only after clearance)

1. Run the staging browser suite and actual visual/usability review. Fix defects and repeat.
2. Complete role/identity scope testing, staging file operations and final security/advisor review. Confirm required feature parity and existing NexPipo operation.
3. Obtain Meng's explicit Cloudflare approval; confirm exact release hashes and an approved rollback route.
4. Deploy once, validate NexPipo, and activate one subsidiary at a time after separate clearance and verification. No Google Calendar sync for new subsidiaries unless separately requested.

## Follow-up security audit

See [database boundary closure and staging runbook](ORBIT-PHASE-2H-SECURITY-AND-STAGING.md) for the 33 function and 22 direct-table checks, index migration, and prepared executable browser/file gates.
