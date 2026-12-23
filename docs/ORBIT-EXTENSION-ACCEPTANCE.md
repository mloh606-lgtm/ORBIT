# ORBIT extension acceptance — source candidate, 23 December 2026

## Implemented in source
- Corrected malformed and duplicated SQL in the staged NexPipo roster migration, including the fixed-slot In-tray constraint and current-roster preservation on recovery. The replacement positive-slot constraints are added before removing the old upper limits.
- Added a staged additive private subsidiary capacity and Cookie Ledger migration. Capacity defaults are per subsidiary, changes are administrator-only with optimistic revision checks. The ledger is keyed by subsidiary and activity, with server-side reconciliation, append-only transactions, pagination, adjustments and period resets. No legacy cookie or workspace table is changed by this migration.
- Existing ORBIT capacity and cookie screens use subsidiary-scoped RPCs for sister workspaces. NexPipo uses existing RPCs. Unavailable capability fails closed; the code does not fall back to NexPipo data. Client checks foreign capacity responses and session changes. 
- The existing shared shell and chooser remain intact. Updated browser fixture and added source/VM tests.

## Not applied or verified
Both the corrected roster SQL transaction and the separate additive capacity/cookie test transaction were declined by the database connector. No DDL or production change was applied in this turn. The SQL is intentionally in db/pending, not the automatic migration directory. SQL tests in the same directory must pass before either migration can be promoted. No claim of database-level execution, functional completeness or deployment readiness is made. Source checks are not a substitute for live SQL tests.
The remaining scoped In-tray, recovery operations and legacy datastore conversion still require implementation. Scoped harvest-credit/recovery receipt integration also remains outstanding. Chromium is missing; visual acceptance is unverified. No Cloudflare deployment or paid staging resources.
