# Assigned Authority — migration state

## Applied foundation
Supabase migration `20261223152254_orbit_assigned_authority_foundation` creates a private RLS-enabled register with no client grants and a UUID-bound check. It does not replace any runtime gate yet. It is not a second live authorisation system.

Verified baseline: NexPipo 3 FOREWARD, 3 Executive Nudge, 1 Override, 3 In-tray; 3 planned grants are not bound to a confirmed identity (one person). PipoNex Ops remains active with 2 members and no migrated executive grants. JEV remains draft with zero grants. No user membership, title, activation or business record was modified.

The SQL foundation regression passed 24 verified user/scope/permission combinations, RLS and direct table/function privilege boundaries, draft rejection and unauthenticated rejection. Security advisor reports INFO RLS enabled without policies, intentional because direct client access is denied.

## Staged, not active
- `db/pending/orbit_assigned_authority_register.sql`: Super Admin list/set candidate, expected-state check, verification and audit.
- `db/pending/orbit_assigned_authority_runtime_core.sql`: six endpoint candidates. Never apply alone.
- `admin.html`: independent authority switches, help notes; hidden historical executive matrices retained temporarily for compatibility.
- `tests/orbit-assigned-authority-ui.cjs`: switch rendering and request payload test passes.

## Release blockers
1. Reconcile migrated grants against current legacy appointments while holding locks; resolve unverified identity using existing confirmed identity workflow. Do not expand entitlements by title or activate drafts.
2. Convert all remaining runtime callers, including private guard_foreward_nudge, raw legacy In-tray INSERT authorization, generic workspace payload writes, outcome/commitment/harvest paths, member modify/remove protection, old role setter and executive kit; audit RLS helper dependencies and revoke legacy write bypasses. Do not permit arbitrary direct nudge payload changes based on send permission alone.
3. Return explicit authority flags from directory, bootstrap, scoped context and open activities. Replace designation predicates and labels in index, workspaces, FOREWARD and shared setup; preserve usual personas. Ensure Nudge/override are independent grants (override cannot send without send authority).
4. Prevent stale grants from reviving after membership removal, deactivation, identity changes or re-addition; verify grant management has no escalation and no self-lockout of super-admin accounts. Clear retired title-based controls only after replacement works.
5. Run transaction-backed tests for allow/deny, direct RPC/REST access, cross-subsidiary leakage, grant/revoke, standard/custom/override cooldown, In-tray, ordinary nudge acknowledgement, PipoNex Ops and NexPipo live parity. The committed source-level tests are not substitutes for these. Validate desktop and mobile.
6. Refresh release manifest, coordinate database and client cutover; do not push main or trigger Cloudflare before release approval.

No production cutover or deployment performed. Pending SQL is not a runnable production release as a whole.
