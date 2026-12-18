# Horizon R6.8 assurance — authorisation review (18 Dec 2026)

**Status: HOLD for live migration confirmation.** No permission, configuration or data changes were applied. The migration request expired, a corrected retry was not confirmed; subsequent read-only catalog check verified 3 affected tables still have unsafe privileges and both account guards remain unchanged.

## Confirmed critical/high findings
- P0: unused TRUNCATE and TRIGGER grants exist on `orbit_workspace`, `orbit_allowed_emails` (authenticated) and `orbit_google_events` (anon and authenticated). PostgreSQL row security does not cover TRUNCATE. Revoke these grants without changing ordinary access or service-role privileges. No truncate or destructive test was run.
- P1: the member-administration and removal procedures do not protect executive accounts from non-CEO administrators. Removal lacked the existing shared membership write lock. Proposed guard leaves ordinary team administration, own executive display-name edit and CEO management of COO intact; existing roles remain unchanged.
- P1: calendar assignment has four existing permitted update columns but only a restrictive update policy; no permissive update policy exists. Proposed narrowly matched permissive policy enables active admin/lead/pm only; verify on synthetic calendar fixtures before release.
- P2: 58 existing ORBIT policies contain direct session-constant auth calls eligible for initialization-plan optimization. Candidate SQL retains role, command, permissive/restrictive type and all predicates; wraps only unwrapped auth.uid()/auth.jwt(). No measured speedup yet.
- Multiple permissive project-read policies require separate review because current read behavior might be intentional. Do not broaden or narrow access without explicit acceptance.
- Password protection advisory and shared-tenant isolation remain open.

## Function inventory (catalog/source review, not authenticated execution)
32 privileged public functions reviewed, 31 callable by authenticated users; zero callable by anon. All use a fixed empty search path. The service-only Google import function is not granted to authenticated/anon. The workspace persona/FOREWARD nudge/integrity guards exist. Current role checks rely on authenticated user and active membership, with function-specific restrictions. This is not a penetration test.

| Function | Intended gate (source) | Authenticated execute | Anonymous execute | Role-case test |
|---|---|---|---|---|
| orbit_admin_members | Admin | Yes | No | Pending |
| orbit_apply_google_events | Service-only | No | No | Pending |
| orbit_approve_harvest_credit | Admin | Yes | No | Pending |
| orbit_capacity_baseline | Active read; admin write | Yes | No | Pending |
| orbit_cookie_adjust | Admin | Yes | No | Pending |
| orbit_cookie_refresh | Active member | Yes | No | Pending |
| orbit_direction_response | Working assigned lead | Yes | No | Pending |
| orbit_executive_authorisations | Admin | Yes | No | Pending |
| orbit_executive_nudge | CEO/COO | Yes | No | Pending |
| orbit_manage_member | Admin | Yes | No | Pending |
| orbit_outcome_response | Working lead submit; independent admin review | Yes | No | Pending |
| orbit_project_directory | Active member | Yes | No | Pending |
| orbit_reconcile_request | Admin | Yes | No | Pending |
| orbit_reconnect_activity | Admin | Yes | No | Pending |
| orbit_reconnect_replace | Admin | Yes | No | Pending |
| orbit_reconnect_return | Admin | Yes | No | Pending |
| orbit_record_meeting_decision | Admin | Yes | No | Pending |
| orbit_recording_history | Admin | Yes | No | Pending |
| orbit_recording_prune | Admin | Yes | No | Pending |
| orbit_recording_settings | Admin | Yes | No | Pending |
| orbit_recording_storage | Admin | Yes | No | Pending |
| orbit_recovery_manage | Admin | Yes | No | Pending |
| orbit_recovery_receipts | Admin | Yes | No | Pending |
| orbit_recovery_status | Admin | Yes | No | Pending |
| orbit_remove_member | Admin | Yes | No | Pending |
| orbit_retire_request | Admin | Yes | No | Pending |
| orbit_route_request | Admin | Yes | No | Pending |
| orbit_set_executive_role | CEO | Yes | No | Pending |
| orbit_system_health | Admin | Yes | No | Pending |
| orbit_team_roster | Active member | Yes | No | Pending |
| orbit_valid_harvest_credits | Active member | Yes | No | Pending |
| orbit_write_workspace | Active membership + workspace persona trigger | Yes | No | Pending |

## Staged changes (not migration history)
1. `R68-security-pending.sql`: grant revocation + account guard fixes; apply first with owner approval. Verify all 23 ORBIT tables retain RLS, no app-level TRUNCATE/TRIGGER grants, 31 authenticated and zero anonymous privileged-function grants; verify roles unchanged. Do not execute TRUNCATE.
2. `R68-calendar-assignment-pending.sql`: staged correction for existing assignment feature, separate approval and isolated fixture test.
3. `R68-rls-performance-pending.sql`: compare policy definitions for drift, apply only with confirmed migration, verify count and exact policy scope, run before/after read-only role checks and advisors.
4. Authenticated UAT and restore rehearsal still require isolated staging fixtures/accounts and owner sign-off.

Do not mark R6.8 deployed or commercial release cleared until confirmations and evidence are recorded.
