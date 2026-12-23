# PipoNex Group — ORBIT subsidiary programme

## Mandatory design requirements
- One ORBIT application with multiple independent operational workspaces and one sign-in identity per person.
- One FOREWARD at PipoNex Group level: consolidated oversight and subsidiary filters only for the executive memberships the current user is authorised to access. No separate subsidiary FOREWARD instances.
- Initial operational workspaces: NexPipo (existing live workspace), PipoNex Ops (parent company's operating team, draft), JEV (sister division, draft). Group oversight is not a fourth operational workspace.
- Exactly two designated Super Admins, with equal cross-subsidiary administration privileges. Existing administrators do not become Super Admins automatically.
- A person's membership record holds subsidiary-specific persona, CEO/COO designation and access status. The same identity can have different roles across subsidiaries.
- CEO/COO logic is shared across all subsidiaries; access must be enforced server-side, not by filtering a shared response in the browser.
- Concise instructions must remain beside every setup form. Preserve current interface, navigation, performance and existing data.

## Phase 1: registry and draft setup
Settings & Governance → Subsidiaries:
1. Meng Loh and Stephanie Ong are the two confirmed Super Admins. No self-elevation.
2. NexPipo is registered using the existing legacy workspace identity; PipoNex Ops and JEV are registered as drafts. Use Create draft to add further subsidiaries.
3. Select the draft, enter a person's sign-in email, select persona and CEO/COO if appropriate, then save. Repeat per subsidiary. Edit the row to revoke draft access.
4. Drafts cannot be opened or invite users. Do not put new sister-division users into the legacy allowlist. That still grants the existing workspace's access.

The registry deliberately cannot activate subsidiaries and is not used for runtime business-data authorization. It is isolated from current data; existing roles continue to work. The legacy membership seed is a snapshot, not a second live identity source. At cutover reconcile the snapshot with current legacy users.

## Required cutover, before onboarding real sister-division users
1. Inventory all exposed tables, views, definer functions, triggers, storage policies, jobs and Edge Functions. Identify hard-coded singleton workspace/organisation accesses, global slots and global executive-role checks. Include legacy and less frequently visited pages.
2. Tenant-scope workspace and organisation profiles, business objects (projects, customers, decisions, risks, milestones, metrics, scenarios, intray, meetings), calendar/Google sync, timeline/acknowledgements, activity leases, cookie ledgers, direction commitments/outcomes/credits, documents/storage/workpacks, personas, recording/recovery and audit history. Use composite keys or validated tenant foreign keys for related objects; preserve existing ID semantics within the original workspace.
3. Server-authorize every request from authenticated identity plus explicit subsidiary identifier. Security-definer RPCs must independently enforce membership and role rather than trusting client filters. No global legacy fallback for a new subsidiary. Existing clients must be blocked from reading sister-company records. Revoke directly callable legacy paths before activation.
4. Treat membership and executive designation as the single runtime authority. Configure two Super Admins through an audited operator procedure; ensure both active, and prevent leaving fewer than two at cutover. Confirm required group CEO/COO access explicitly.
5. Connect ORBIT, FOREWARD and admin to the same validated workspace context. Keep tab/session/cache and draft keys subsidiary-specific; release edit locks and flush or preserve unsaved changes before switching. Use a compact header selector; no new navigation layer. Scope all background requests, realtime subscriptions and request callbacks; discard stale responses. Show a concise instruction next to the switcher.
6. Backfill all existing records to the original subsidiary with a checkpoint and row-count/summary reconciliation. Initialise new subsidiary empty. No production copy to a sister division.
7. Verify with two subsidiaries and multiple roles: request forgery, direct table/RPC access, ID substitution, revoked membership, mixed-role CEO/COO, observer, same user across two tenants, stale tab/refresh, subscriptions, files, timeline, calendar and sync, lock isolation, history recovery, caching, mobile and performance. Run existing regression suites. Security and performance advisories must be reviewed.
8. Only then enable active workspace selection, invitations and new subsidiary access. Deployment requires Meng's approval; do not consume Cloudflare credits automatically.

## Confirmed decisions and remaining gates
- Two Super Admins: Meng Loh and Stephanie Ong (confirmed and appointed).
- Three operating workspaces: NexPipo, PipoNex Ops, JEV (registered). Only NexPipo is live.
- Single PipoNex Group FOREWARD; until cutover its live totals are explicitly labelled NexPipo only.
- No new executive or subsidiary membership granted without explicit instruction. Global administrative governance does not imply group-wide operational authority.
- Full tenant isolation and authorised group consolidation remain release gates.
