# FOREWARD CEO Nudge

The CEO action chooser and issue-review stack now offer Nudge separately from Request update. Nudge sends a Focus suggestion to the existing accountable person's My Day. Request update retains the Update type.

## Release gate
Before publishing the HTML, review and apply `supabase/migrations/20261216153000_foreward_ceo_focus_nudge.sql` to the existing Orbit database; the migration adds Focus to the executive nudge RPC allowlist without relaxing its administrator, active recipient, closed-record or duplicate-send checks. Compare the live function definition before applying. No deployment or migration is implied by this source commit.

Verify in an authorised browser with a synthetic activity: send a Nudge and confirm it reaches My Day, accept/defer/dismiss, confirm Request update remains distinct, and verify rejection of non-admin, closed activities and duplicates. Seven isolated JavaScript handler tests passed; live delivery remains untested.

Rollback: revert the HTML change; restore the previous RPC allowlist only if necessary after checking for concurrent schema changes.
