# B.4C Access Matrix

Candidate mapping, not operational authorization. No existing grants widened. All custom assignments remain disabled.

| Permission | Enforcement surface | Required constraint / outstanding inspection |
|---|---|---|
| workspace.view | orbit_workspace SELECT | Active membership; shared payload cannot isolate fields |
| horizon.view | orbit_workspace SELECT | Same shared payload; screen restriction alone insufficient |
| workspace.write | orbit_write_workspace | Retain revision and persona_write_guard |
| activity.create | orbit_persona_write_guard | Classify new activity; creator and owner constraints |
| activity.edit_own | orbit_persona_write_guard | Compare old/new activity; creator ownership |
| plan.personal | orbit_persona_write_guard | Restrict planDate/planOrder to authorised activity |
| document.upload | orbit_documents; orbit_document_versions; storage.objects | Retain owner, visibility, path and active nonobserver guards |
| nudge.send | orbit_executive_nudge | Inspect actual RPC role and activity scope before wiring |
| team.coordinate | orbit_persona_write_guard; orbit_google_events UPDATE | Retain assignment and calendar column restrictions |
| project.create | orbit_projects INSERT | Currently admin-only; no elevation |
| project.milestone_risk | orbit_milestones; orbit_risks | Currently admin-only; no elevation |
| project.approve | orbit_outcome_response | Retain independent reviewer and version checks |
| foreward.view | foreward.html; underlying read policies | Admin-only UI today; data exposure audit required |
| account.manage | orbit_manage_member; orbit_remove_member | Admin only; preserve last admin |
| persona.assign_standard | orbit_manage_member | Admin only; standard roles only |
| catalogue.manage | orbit_write_workspace | Identify catalogue fields before wiring |
| accesslog.view | orbit_recording_history | Access log category and admin guard; verify scope |
| audit.view | orbit_recording_history; orbit_recovery_receipts | Retain admin guard |
| cookie.admin | orbit_cookie_adjust | Retain admin guard and ledger integrity |

## Missing permission coverage (proposed, not adopted)
Calendar sync, routing/recovery/retirement, Harvest approval, baseline administration, recording settings/prune, recovery restore, document sharing/linking, commercial data visibility, activity deletion, commitment/outcome submission and review. Split read/write and scope where necessary. Confirm before adding new privileges. Shared workspace JSON needs field-level separation before granular read permissions can be promised.
