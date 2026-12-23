# ORBIT ↔ FOREWARD application switching
23 December 2026 · Source-only candidate; no deployment

## UX review against Juliana's design standards
- Same app switcher order and current-app indication at the top of ORBIT, FOREWARD and the subsidiary workspace surface. Distinct app colour schemes and respective favicons remain.
- App navigation stays in the same tab. Workspaces remains a choice of authorised subsidiaries; explicit NexPipo selection enters its existing ORBIT surface directly rather than displaying another "Open" stop.
- When a verified active subsidiary is loaded, its URL is updated with its identifier. The FOREWARD link preserves the originating workspace as a return hint, and specifies an executive target only for an eligible appointment. FOREWARD's ORBIT link uses this return destination; the destination still independently checks the current user and membership.
- The existing detailed executive screens remain NexPipo-only. An authorised active subsidiary requested from ORBIT opens the group register and highlights its row; non-executive membership does not confer FOREWARD authority.
- The switcher does not carry auth tokens or confidential record data between pages. Authenticated data is not cached by this change. BFCache restores revalidate the session; unsaved forms/ongoing mutations are protected. Static preconnect hints are used on the core and subsidiary pages.

## Evidence
- 29 regression suites; 32 runtime fingerprints; 25 runtime JavaScript syntax checks; release dependency allowlist.
- New route tests cover non-executive return hints, authorised executive targets, malformed/untrusted URL hints, same-tab layout source contracts, legacy routing, session revalidation and unfinished mutations.
- Chromium launch attempted; the executable is missing in the available test environment. Actual desktop/mobile rendering, navigation timing, and Juliana acceptance are **not verified**.
- No change to database access policies, activation states, or executive roles. PipoNex Ops is the active database pilot; JEV remains draft. No Cloudflare deployment.

## Live acceptance (after authorised deployment)
1. At desktop 1280px and phone 375px, switch ORBIT → FOREWARD → ORBIT. Confirm the switcher is readable and consistently positioned, does not wrap out of the viewport, and opens no new tab.
2. From Workspaces choose PipoNex Ops. Confirm workspace context and data, switch to authorised FOREWARD, then return to exactly PipoNex Ops. Confirm NexPipo detailed executive records remain explicitly scoped to NexPipo.
3. Verify no FOREWARD link for a user with no executive memberships, and no elevated access through copied URLs. Verify a wrong or revoked subsidiary URL produces a clear permission message.
4. Confirm cancelled unsaved change prompts retain state and in-flight saves/uploads cannot be interrupted by the switcher. Confirm browser back/forward and account changes do not display a previous user's records.
5. Repeat from an authorised CEO/COO of an active subsidiary when such an appointment is actually made. Verify requested group row highlights, scoped review, return link, no cross-subsidiary actions, and the app-specific favicon.
6. Record real screenshots and timing before visual sign-off. Do not infer live performance from static tests.
