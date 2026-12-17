# Executive authorisation matrix

Executive designation is separate from the standard Orbit system persona.

| Designation | Send Foreward Nudge / Request update | Change executive designation |
|---|---|---|
| CEO (active administrator) | Yes | Yes — assign or remove COO |
| COO (active administrator) | Yes | No |
| None | No | No |
| Disabled account | No | No |

The existing activity, active recipient and duplicate-nudge checks are retained. Normal Orbit supportive suggestions and existing operational permissions are not changed. The Foreward RPC checks current database designation rather than trusting UI or client-provided identity. The workspace trigger also rejects new executive-origin nudges from undesignated users.

Management UI: Orbit Administration → Access & personas → Executive authorisation. All current administrators may inspect the matrix. Only the active CEO may assign COO to an active administrator; the CEO designation itself is provisioned separately by the database operator. The schema migration in this repository deliberately omits private live account assignments.

Tests: non-delivering permission probes with simulated signed-in claims, invalid designation calls, rolled-back shared-workspace write attempt, and isolated matrix UI checks. These do not establish that an unregistered account can sign in. A recipient must have a valid authorised sign-in account.