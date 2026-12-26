# ORBIT Data Management Kit 1.0 — Activities

Settings > Super Admin Kit > Data Management Kit. Authenticated Group Super Admin AND active admin membership in selected subsidiary required. No service credentials or identity substitution.
- CSV/XLSX first worksheet (values only, 5 MB, up to 100 rows); downloadable CSV template; field mapping. CSV update uses permanent IDs. Blank update fields are unchanged; [clear] clears optional fields. Stage Done is permitted only for the actual accountable owner.
- Export selected activities in CSV or complete JSON; actual actor and IDs are audited.
- Server preview is read-only, validates row-level rules and dependency checks; any rejected row blocks execution. Existing or equivalent import records are skipped. Confirm binds operation, revision, original rows, request ID and actor. A single workspace transaction checks active leases, writes one revision using canonical persistence, protects a recovery checkpoint, and records audit details.
- Existing creator identity immutable. Protected history, closed and linked activities are not physically deleted. Cancel ordinary open work to preserve history.
- Existing three-protected-checkpoint limit retained. The kit shows protected revisions; an administrator must export an older revision, verify the backup, and explicitly release protection before a further batch if full. Release is audited and never deletes the snapshot, but normal retention can later prune it. Export excludes private documents.
- Recovery is via existing recovery tools and existing link/history checks. No unconditional historical overwrite.
- Rollback UI: revert this commit. Backend rollback: revoke authenticated EXECUTE on the public RPC and internal function; no existing routine or policy has been altered. Restore a specific data change via normal recovery preview.
- Positive live acceptance must use a real authorised ORBIT session. Direct SQL with null auth.uid() is expected to reject.
