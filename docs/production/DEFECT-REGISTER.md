# Production defect and risk register — initial baseline

Priority: P0 critical (block all release), P1 high (block commercial release), P2 planned improvement. Findings are not automatically proven defects; each requires disposition.

| ID | Priority | Finding | Acceptance / next action | Status |
|---|---|---|---|---|
| ORB-001 | P1 | Public hosting serves tests, SQL migrations, readme and legacy/demo pages | Deploy only approved runtime artifact, verify excluded routes return 404/403 and required routes work | Root exclusion deployed; sampled docs/test/SQL now 404; full allowlist deployment pending |
| ORB-002 | P1 | Stale release fingerprints, no automated repo gate | Current fingerprints, repeatable fail-closed local tests and artifact; verify deployed manifest / hashes | Implemented; root deployment and sample exclusion verified; full package acceptance pending |
| ORB-003 | P1 | 31 authenticated-callable privileged functions | Inventory SQL, validate role/record scope, test authorised and denied roles incl CEO/COO, ordinary member and inactive user; preserve legitimate operations | Open |
| ORB-004 | P1 | Leaked-password protection disabled | Review plan availability/cost; enable where supported, otherwise document compensating policy | Open; no paid change authorised |
| ORB-005 | P1 | Shared-tenant isolation unproven; singleton workspace model | Choose isolated per-customer deployment or redesign tenancy; demonstrate no cross-customer data access | Open; blocks shared SaaS |
| ORB-006 | P1 | No rehearsed backup and restore; migration history incomplete in repo | Inventory all relevant schema; restore synthetic/staging backup, verify data/roles and timed rollback | Open |
| ORB-007 | P1 | Authenticated production acceptance pending | Complete UAT matrix in isolated staging, plus safe authenticated smoke check in live | Open |
| ORB-008 | P2 | 58 RLS performance advisories and one permissive policy warning | Benchmark, review relevant policies and query plans; prove semantics preserved before migration | Open |
| ORB-009 | P2 | Mixed floating/pinned SDK versions | Pin and unify after browser/auth/calendar regression, no unverified dependency upgrade | Open |
| ORB-010 | P2 | Large monolithic HTML and duplicated historical pages | Incremental extraction by module, preserve behavior; track bundle sizes and interaction timings | Open |
| ORB-011 | P2 | No measured mobile startup latency or actual device accessibility acceptance | Device tests, safe areas, focus/keyboard, landscape, contrast, error states; record baseline | Open |
| ORB-012 | P2 | Outdated pilot documentation and broken legacy showcase references | Update product docs and keep showcase out of production package | Docs updated; package excludes showcase |
| ORB-013 | P1 | No independent authenticated six-stage calendar completion evidence | Verify both calendars, six stages, duplicates, edits/cancellation, notes retained | Transport fixed; aggregate import observed; UAT pending |
| ORB-014 | P2 | Repository workflow not automated | Run local release gate each change; enable automated CI only after checking owner's available credits | Local gate implemented |

| ORB-015 | P0 | Unnecessary TRUNCATE/TRIGGER grants on three core tables | Revoke from application roles; verify catalog, no destructive test | Candidate staged; confirmation expired, still open |
| ORB-016 | P1 | Non-CEO admin can affect executive account status; removal lacks shared membership lock | Approved security migration; role scope and concurrent removal verification | Candidate staged, not applied |
| ORB-017 | P1 | Existing calendar assignment update is missing permissive RLS policy | Match existing coordinator scope and four granted fields; fixture tests | Candidate staged, not applied |

See [R6.8 authorisation review](R68-AUTHORISATION-REVIEW.md). No destructive production test, credential exposure, access-policy change, paid plan change or commercial certification is authorised by this register.
