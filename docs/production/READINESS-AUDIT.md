# ORBIT Horizon R6.7 — seven-pass production-readiness audit

**Date:** 18 December 2026 (MYT)  
**Baseline:** `b0a538b0a5293b4935addca132ea91d66bbaf710`  
**Decision:** HOLD external commercial launch. Continue internal controlled use. Feature freeze recommended; defect fixes and acceptance evidence only.

## Scope and evidence
Read-only repository, deployed asset, database metadata and aggregate integrity inspection; offline execution of all eleven tracked regression suites. No production records, roles, configuration, or migrations changed. Not a penetration test or complete authenticated UAT. Chromium executable unavailable in audit environment.

| Pass | Result | Evidence and next action |
|---|---|---|
| 1 Architecture | PARTIAL | 65 source files retrieved with matching reported Git blob IDs; core index 261,595 bytes, FOREWARD 163,606 bytes, admin 67,381 bytes. Mixed floating and pinned Supabase SDK versions; legacy/demo pages remain. Introduce explicit runtime allowlist, pin/test SDK, then extract shared modules incrementally. |
| 2 Functional integrity | PARTIAL | 11/11 existing regression suites passed, including nudge designation, 28 startup logic tests, 28 choreography attribution cases, 22 mobile checks, cookie states, search and calendar. Browser, authenticated transactions and complete action inventory pending. |
| 3 Security | HOLD | All 23 ORBIT ordinary public tables have RLS; 32 SECURITY DEFINER functions, none executable by anon, 31 executable by authenticated users. Access warnings do not establish exploitation. Review each privileged function and test deny/allow cases. Leaked-password protection disabled. Live host serves development test and migration source and legacy/demo routes. Restrict production deployment to approved runtime files. |
| 4 Integrity | PARTIAL | 1 workspace row and 1 organisation row; 255 active Google imports; 0 duplicate calendar event keys; 0 invalid event ranges; latest import 18 Dec 11:53 MYT. These facts do not prove all six stages completed or concurrent writes are safe. Test stale revisions, cancellation, notes retention, choreography restore, and backup round trip. |
| 5 Performance | PARTIAL | Sampled live file requests returned 200 in approx. 2.5–4.3 s from audit runner, not user-device startup timings. 58 RLS init-plan and 1 multiple permissive policy advisory. Benchmark before tuning. |
| 6 UI/UX | PARTIAL | Existing desktop/mobile, landscape and action layout contracts pass. 13 HTML files scanned; no inline JS syntax errors; two broken references to ./admin.html in showcase/full-v3.html (legacy/demo, exclude from production). Real-device and accessibility acceptance pending. |
| 7 Operations | HOLD | 18/18 sampled live files byte-identical to baseline (13 runtime and five development/legacy files). Existing release manifest 5/6 outdated hashes, no repository CI workflow, six migration files vs 62 applied migrations in shared Supabase project (not necessarily all ORBIT). No full restore rehearsal. Introduce reproducible local gate and allowlisted production packaging; rebuild schema inventory; confirm deployment and rollback. |

### Exact deployment sample
All 18 requested files returned HTTP 200 and matched local baseline bytes: index, foreward, admin, horizon, orbit-intray, weekly-agenda, system-health, personas, reset-password, orbit-google-calendar.js, orbit-product-r51.js, orbit-mobile-r45.css, orbit-jar-r66.webp, foreward-full.html, showcase/full-v3.html, README.md, supabase/migrations/orbit_google_events.sql, tests/orbit-calendar-sync.cjs. Thus 13 runtime and five dev/legacy files. This is an unauthenticated static-asset check; not application authorisation verification.

### Commercial scope
Current singleton workspace and organisation schema is suitable for evaluation as a single-organisation deployment. Do not claim tenant isolation or launch shared multi-customer SaaS until tenant boundaries, cross-tenant negative tests, onboarding, retention and incident response are implemented and evidenced. Separate per-client environment is a possible initial commercial model; owner decision required.

### Remediation references
- [Supabase password security](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection)
- [Privileged function advisory](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable)
- [RLS initialization advisory](https://supabase.com/docs/guides/database/database-linter?lint=0003_auth_rls_initplan)
- [Multiple permissive policies](https://supabase.com/docs/guides/database/database-linter?lint=0006_multiple_permissive_policies)

See [defect register](DEFECT-REGISTER.md), [acceptance matrix](UAT-MATRIX.md), [release procedure](RELEASE-PROCESS.md). Release after all blockers are closed with evidence and owner approval.

### Post-audit containment and controls — 18 December 2026
Committed the local release gate and 29-file deployment allowlist, refreshed fingerprints, and added root `.assetsignore`. Tested on the live Workers endpoint after deployment: `index.html` HTTP 200; audit document, sampled test and sampled SQL migration each HTTP 404. Development-source containment verified for these sampled paths. The full allowlist artifact has not been deployed: legacy/demo route retirement and complete package acceptance are still pending. No runtime business logic or database permission changed. All 11 suites, 28 runtime fingerprints and 21 JavaScript syntax checks passed.
