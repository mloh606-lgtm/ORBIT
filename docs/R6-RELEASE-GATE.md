# R6.0 release assurance gate

Status: HOLD — 2026-12-04. Feature freeze; defect repairs only until acceptance.

| Gate | Required evidence | Current status |
|---|---|---|
| Deployment | Cloudflare deployed commit matches tested candidate; public routes and assets load | BLOCKED: endpoint not verified |
| Settings | Save/reload across sessions, reset defaults, permission checks; capacity settings persistence | FAIL: capacity scenario settings transient |
| Database | RLS and trigger inventory; positive and negative tests of workspace/project integrity, role boundaries and RPCs | PARTIAL: 24/24 public tables RLS; seven relevant triggers enabled; behavior untested |
| Security | Review 16 privileged RPC advisory findings, eight no-policy tables, password protection configuration | OPEN |
| Authenticated UAT | Administrator and restricted test persona; login, logout, task ownership, co-lead, CRM pilot/won, milestone weights, in-tray, calendar, FOREWARD, recovery | NOT RUN |
| Regression | Desktop/mobile, empty data, duplicate IDs, invalid values, stale writes, settings reset, cross-module totals | NOT RUN |
| Recovery | Staging backup/restore and rollback rehearsal; no destructive production tests | NOT RUN |

Acceptance: all critical and high defects closed; all required gates evidenced; explicit owner sign-off. No production data changes for test purposes without approval. Use isolated staging fixtures and restricted test accounts. Preserve existing administrators. Record tested commit, deployment ID, test date, expected/actual outcome and evidence for each case. Advisory findings require disposition, not blanket privilege changes. This document is a manual release gate, not automated CI enforcement.
