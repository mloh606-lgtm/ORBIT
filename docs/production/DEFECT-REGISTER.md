# Production defect and risk register — 18 December 2026 audit reconciliation

Priority: P0 critical (block all release), P1 high (block commercial release), P2 planned improvement. Findings are not automatically proven defects; each requires disposition.

| ID | Priority | Finding | Acceptance / next action | Status |
|---|---|---|---|---|
| ORB-001 | P1 | Public hosting serves tests, SQL migrations, readme and legacy/demo pages | Deploy only approved runtime artifact, verify excluded routes return 404/403 and required routes work | Root exclusions deployed; sampled excluded routes verified; full allowlist deployment pending |
| ORB-002 | P1 | Stale release fingerprints, no automated repo gate | Current fingerprints, repeatable fail-closed local tests and artifact; verify deployed manifest / hashes | 28 fingerprints inspected: 27 match, index.html differs; 29 allowlist files accounted for; gate rerun pending |
| ORB-003 | P1 | 31 authenticated-callable privileged functions | Inventory SQL, validate role/record scope, test authorised and denied roles incl CEO/COO, ordinary member and inactive user; preserve legitimate operations | 31 functions inspected; 310 initial combinations screened; seven targeted negative cases passed; creator-recipient acknowledgement passed; full positive and browser UAT pending |
| ORB-004 | P1 | Leaked-password protection disabled | Review plan availability/cost; enable where supported, otherwise document compensating policy | Deferred by owner 18 Dec 2026; no paid upgrade authorised |
| ORB-005 | P1 | Shared-tenant isolation unproven; singleton workspace model | Choose isolated per-customer deployment or redesign tenancy; demonstrate no cross-customer data access | Single-organisation architecture confirmed; dedicated deployment recommended; customer provisioning validation pending; shared SaaS blocked |
| ORB-006 | P1 | No rehearsed backup and restore; migration history incomplete in repo | Inventory all relevant schema; restore synthetic/staging backup, verify data/roles and timed rollback | Rollback-only live workspace recovery rehearsal passed 8 checks; full database disaster recovery and migration reconciliation pending |
| ORB-007 | P1 | Authenticated production acceptance pending | Complete UAT matrix in isolated staging, plus safe authenticated smoke check in live | Open |
| ORB-008 | P2 | 58 RLS performance advisories and one permissive policy warning | Benchmark, review relevant policies and query plans; prove semantics preserved before migration | 61 performance findings resolved; advisor WARN cleared; latency benchmark pending |
| ORB-009 | P2 | Mixed floating/pinned SDK versions | Pin and unify after browser/auth/calendar regression, no unverified dependency upgrade | Open |
| ORB-010 | P2 | Large monolithic HTML and duplicated historical pages | Incremental extraction by module, preserve behavior; track bundle sizes and interaction timings | Open |
| ORB-011 | P2 | No measured mobile startup latency or actual device accessibility acceptance | Device tests, safe areas, focus/keyboard, landscape, contrast, error states; record baseline | Open |
| ORB-012 | P2 | Outdated pilot documentation and broken legacy showcase references | Update product docs and keep showcase out of production package | Docs updated; package excludes showcase |
| ORB-013 | P1 | No independent authenticated six-stage calendar completion evidence | Verify both calendars, six stages, duplicates, edits/cancellation, notes retained | Transport fixed; aggregate import observed; UAT pending |
| ORB-014 | P2 | Repository workflow not automated | Run local release gate each change; enable automated CI only after checking owner's available credits | Local gate implemented |

| ORB-015 | P0 | Unnecessary TRUNCATE/TRIGGER grants on three core tables | Revoke from application roles; verify catalog, no destructive test | Closed: eight unnecessary grants revoked and catalog verified |
| ORB-016 | P1 | Non-CEO admin can affect executive account status; removal lacks shared membership lock | Approved security migration; role scope and concurrent removal verification | Applied; admin removal of CEO and COO designation change denied in live rollback tests; concurrent removal test pending |
| ORB-017 | P1 | Existing calendar assignment update is missing permissive RLS policy | Match existing coordinator scope and four granted fields; fixture tests | Applied; coordinator update policy verified in catalog; authenticated calendar fixture tests pending |

See [R6.8 authorisation review](R68-AUTHORISATION-REVIEW.md). No destructive production test, credential exposure, access-policy change, paid plan change or commercial certification is authorised by this register.

## Additional findings

| ID | Priority | Finding | Acceptance / next action | Status |
|---|---|---|---|---|
| ORB-018 | P1 | Non-executive nudge removal or non-recipient acknowledgement | Preserve retained activity nudges; enforce recipient response; verify legitimate assigned-recipient workflow | Live migrations applied; negative tests passed; creator-recipient positive test passed; assigned-recipient UAT pending |

Database tests used rollback-only transactions. No full commercial acceptance or deployment approval is implied. Live database migration source reconciliation remains outstanding.
