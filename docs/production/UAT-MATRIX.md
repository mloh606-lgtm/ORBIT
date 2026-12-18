# ORBIT production acceptance matrix

Run against isolated synthetic staging records first. Do not create, alter, cancel or delete production business records for testing. Record tester, device, timestamp, tested commit, expected/actual and evidence. Real production smoke testing should be non-mutating except explicitly approved roles or normal business operations.

| Area | Acceptance case | Status |
|---|---|---|
| Identity | Valid/invalid login, expired session, reset password, logout; account switch has no stale data | Pending |
| Role controls | CEO/COO can nudge; member/observer/inactive/anonymous denied server-side; only CEO can designate lead; account identity attributable | Pending authenticated |
| Activities | Create/edit/complete/reopen, owner and due date, filters and search, no duplicate on repeat submit | Pending |
| Choreographer | Drag and tap on mobile; attribution for moved items, none when in natural order, restore original date/order | Offline pass; device pending |
| Calendar | Both sources six stages; 6/6 reported; partial error retains existing meetings; no duplicates; changed Google time/cancellation; internal notes retained | Offline pass; authenticated pending |
| Cookie Jar | All bite states and empty/overflow; scores agree with ledger; no duplicated credits | Offline pass; live transaction pending |
| Customers/Projects | Search, assign, pipeline, filters, project/owner permissions, consistency between modules | Pending |
| FOREWARD | Startup, search all four record types, rolodex, urgency, nudge, restricted user, refresh | Offline pass; authenticated pending |
| Horizon | Project dashboard counts match source records; drill-down, ownership and reporting | Pending |
| Admin | Roster, configuration, persona changes, audit trail, health, denial for unauthorised changes | Pending |
| Data conflicts | Two sessions updating same/different records, stale revision handling, no lost edits | Pending |
| Mobile | Portrait/landscape on iOS and Android; touch controls, keyboard, safe areas, bottom nav, no clipping | Source pass; physical device pending |
| Desktop | Current Safari, Chrome, Edge; keyboard focus and labels; no console errors | Pending |
| Performance | 10 cold/warm starts each on representative devices/network; report median and p95; no unexplained blank/retry | Pending |
| Deployment | Approved files served, manifest matches; tests/migrations/docs/legacy not served; rollback target known | Baseline matches; exclusion deployment pending |
| Recovery | Restore staging snapshot, recover deleted synthetic object, verify counts/roles, measure RTO and RPO | Pending |
| Tenant isolation | Two unrelated organisations cannot access each other's identifiers, content or metadata | Pending; shared SaaS blocked |

**Acceptance:** no unresolved P0/P1; all required cases pass and owner signs off. Report any deferred P2 explicitly.
