# Phase 2H — database boundary closure and staging runbook

23 December 2026 · Baseline `6ea372e5557d18dc1ad7e6e4a9a85a90934d70b5`

**Release decision: HOLD.** JEV and PipoNex Ops are still drafts, each with zero memberships and no activation marker. No Cloudflare deployment, paid staging branch, new real user or subscription upgrade. NexPipo remains on its existing live path.

## Actual database results

The following new tests executed on the configured Supabase project. Every fixture is synthetic and contained in a transaction ending with ROLLBACK. Both suites passed again after the membership index migration.

| Check | Scope | Result |
|---|---|---|
| Legacy privileged RPC boundary | 33 public SECURITY DEFINER signatures, including both meeting-decision overloads; no anonymous EXECUTE grant | 33/33 |
| Sister-only executive | Actual database-role invocation using a temporary CEO in an isolated active QA subsidiary; no legacy allowlist row | 33/33 denied or returned no legacy rows |
| Unrostered authenticated identity | Same 33 invocations; no legacy or subsidiary membership | 33/33 denied or returned no legacy rows |
| Legacy direct reads | 22 public readable tables × 2 identities | 44/44 zero rows |
| Anonymous direct read grants | All 22 public readable tables | 22/22 absent |
| Private schemas | RLS enabled; no direct authenticated/anonymous table/column grants in ORBIT internal schemas, including activity and edit internals | Pass |
| Legacy workspace/roster comparison | Workspace payload and revision, roster where covered; transactional checks | Preserved |

These are targeted negative-authorization and catalog checks, not an exhaustive penetration test or real network/JWT test. The test requires the expected denial message/code (or an empty project directory); invalid arguments alone are not accepted as authorization evidence. The new suites fail if the audited function/table inventory changes.

The 33 public definer routines have intentional legacy role gates and fixed empty search paths; all retain anonymous denial. The linter still warns because authenticated execution is intentionally needed. Never blanket-revoke these grants without testing their legitimate NexPipo callers.

### Advisor disposition

| Advisor | Action |
|---|---|
| 33 authenticated definer function warnings | Reviewed and exercised as described above. Keep listed for continued regression. No function definitions or grants changed. |
| 27 RLS-with-no-policy notices | Verified application private/default-deny relations have no direct client grants; leave intentionally inaccessible. |
| One unindexed membership foreign key | Resolved by migration `20261223091330_orbit_membership_email_fk_index.sql`. Verified index on `orbit_tenant_internal.memberships(email)`; advisory no longer returned. No membership data or access changed. |
| 15 unused indexes (including the new one) | Observe usage after onboarding; do not drop a new or low-use index purely on this signal. |
| Leaked-password protection | Still disabled. Existing Supabase organisation is on Free. [Supabase password security documentation](https://supabase.com/docs/guides/auth/password-security) states that the leaked-password check is available on Pro and above. Do not upgrade or change live sign-in requirements without Meng's approval. |

## Juliana's browser fixture (zero hosted deployment)

The new `scripts/test-phase2h-admin-browser.cjs` executes the actual admin source and styles with mocked RPCs, at 1280 × 800 and 375 × 812. It checks draft/active/protected distinctions, filtering, designation changes, save/resume, unsaved-note discard cancellation, fail-closed revocation, basic control alignment, touch heights and page overflow. Screenshots are generated in `orbit-qa-screenshots/`; they are synthetic fixtures, not production data. External network requests are intercepted or blocked.

From a local checkout containing the release at the repository root, with Playwright installed:
```sh
npx playwright install chromium
node scripts/test-phase2h-admin-browser.cjs
```
Optionally set `CHROMIUM_PATH` to an installed Chromium executable. Review the screenshots and interact with the local fixture; review the operational workspace and FOREWARD separately using the existing fixtures and staging users. The browser script passed JavaScript syntax checking but could not launch here because Chromium binaries are absent. The screenshots and Juliana's actual approval are still outstanding. The older workspace browser test remains available at `scripts/test-workspaces-browser.cjs`.

## Actual private file transfer — disposable staging only

`scripts/test-phase2h-private-files-staging.cjs` is an executable test using the same Supabase JS upload/download and document RPCs as the app. It requires Node and `@supabase/supabase-js`, a **separate disposable** Supabase database with the equivalent ORBIT schema and an active QA-only workspace, three verified test users (writer admin, observer, outsider), and a publishable/anon client key. Set environment variables locally; do not commit them or paste passwords into issues.

- `ORBIT_QA_CONFIRM=DISPOSABLE-STAGING`
- `ORBIT_QA_URL`, `ORBIT_QA_PROJECT_REF` (hosted only), `ORBIT_QA_PUBLISHABLE_KEY`, `ORBIT_QA_WORKSPACE_ID`
- `ORBIT_QA_WRITER_EMAIL`, `ORBIT_QA_WRITER_PASSWORD`
- `ORBIT_QA_OBSERVER_EMAIL`, `ORBIT_QA_OBSERVER_PASSWORD`
- `ORBIT_QA_OUTSIDER_EMAIL`, `ORBIT_QA_OUTSIDER_PASSWORD`

Run `node scripts/test-phase2h-private-files-staging.cjs`. The script checks that the three identities are distinct with the expected roles and that the workspace is an active **QA** workspace. It rejects the configured production ORBIT host/reference, a service role key, an unconfirmed hosted project reference or a non-QA workspace before attempting any writes. It reserves/uploads/finalizes two small real binary versions, checks SHA-256 of each writer/observer download, idempotent finalization, denied premature read, unrelated upload/download, immutable overwrite, missing-object finalization and stale revision. The two synthetic versions remain in the disposable workspace as evidence; do not use production or fake Storage object rows with SQL.

The runner passed syntax checking and the missing-confirmation and live-host rejection smoke tests. No real file transfers were executed: there is currently no staging branch or disposable QA account set. Creating a paid branch or upgrade needs separate approval. Alternatively use a separately provisioned local test stack with equivalent schema and fixture accounts; this repository's historical migrations alone are not asserted to create a complete blank database.

## Release remaining

1. Real browser run (admin, workspace, FOREWARD) and Juliana actual visual/usability acceptance.
2. Real binary-transfer run in disposable staging, confirm operations/recovery/workpack parity required for go-live, and remaining staging-only bootstrap/legacy rollback tests.
3. Review the Free-plan password warning and decide whether the current security posture is acceptable or an approved upgrade is needed. No automatic spend.
4. Meng approves the exact release; one controlled deployment, NexPipo smoke test, then separate subsidiary activation clearances. Calendar-only for new subsidiaries.
