# Shared ORBIT workspace core — source-only candidate
23 December 2026

## Changes
- Authorised active subsidiaries enter the same existing ORBIT index and desktop/mobile navigation; the explicit subsidiary UUID selects the context. The chooser cannot open draft subsidiaries.
- Shared core RPCs require the subsidiary identity for snapshot, revision, save, edit leases and activity timeline operations. NexPipo delegates to its existing protected legacy functions; other subsidiaries use scoped snapshots and synchronised tagged records.
- New subsidiary roster slots no longer stop at five (positive smallint slots, stable identities). The legacy workspace still uses its existing roster safeguards.
- FOREWARD remains appointment-derived and the switch link targets the selected subsidiary. The existing scoped document, meeting agenda and project registers remain available through explicit panel links. The simplified workspace is no longer the ordinary active-subsidiary entry point.
- No Cloudflare deployment; existing subsidiary statuses and records remain unchanged.

## Acceptance boundaries
- This is a compatible core consolidation, NOT a full functional-parity release. Do not deploy before desktop/mobile visual acceptance and completion of the remaining feature bridges.
- Sister-tenant cookie ledger, capacity baseline, In-tray, recovery, and Google sync are not enabled through legacy routes. Agenda, projects and documents use existing scoped registers rather than the fully integrated legacy tools. Retain pilot register implementation until those routes are safely consolidated.
- Existing single-workspace legacy roster remains protected; full legacy data-model conversion is outstanding.
- SQL rollback tests cover activity lifecycle, roster extension, isolation, revision, edit locks, appointment access and protected tagged records. Two historical suites require initial-state fixtures (draft PipoNex and unconfigured appointments) that are no longer true in the live environment.
- Chromium executable is unavailable in the local runner; executable browser acceptance script is included, but no completed visual acceptance is claimed. Juliana's alignment, stable navigation and compact shared layout principles informed the code, not an independent review.
